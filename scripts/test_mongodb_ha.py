import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from modules.mongodb_ha import runtime


class MongoMemberTests(unittest.TestCase):
    def setUp(self):
        self.nodes = [
            {"ip": f"10.42.32.{i}", "eni": f"eni-{i}", "volume": f"vol-{i}", "host": f"node-{i}.internal"}
            for i in range(10, 13)
        ]
        self.ec2 = Mock()
        self.interfaces = [
            {"NetworkInterfaceId": n["eni"], "PrivateIpAddress": n["ip"], "Status": "available"}
            for n in self.nodes
        ]
        self.ec2.describe_network_interfaces.return_value = {"NetworkInterfaces": self.interfaces}
        self.attachment = dict(InstanceId="i-local", State="attached", DeleteOnTermination=False, Device="/dev/sdf")
        self.volume = dict(VolumeId="vol-11", Encrypted=True, Attachments=[self.attachment], State="in-use")
        self.ec2.describe_volumes.return_value = {"Volumes": [self.volume]}

    def test_eni_winner_gets_its_own_disk_even_when_another_slot_is_free(self):
        self.interfaces[1].update(Status="in-use", Attachment=dict(
            InstanceId="i-local", DeviceIndex=1, Status="attached", DeleteOnTermination=False))
        node = runtime.claim(self.ec2, self.nodes, "i-local")
        self.assertEqual(node["volume"], "vol-11")
        self.ec2.attach_network_interface.assert_not_called()
        runtime.attach_disk(self.ec2, node, "i-local")
        self.ec2.describe_volumes.assert_called_once_with(VolumeIds=["vol-11"])
        self.ec2.attach_volume.assert_not_called()

    def test_wait_for_exclusive_interface_and_attachment(self):
        self.interfaces[0].update(Status="in-use", Attachment={"InstanceId": "i-previous"})
        with self.assertRaises(RuntimeError):
            runtime.claim(self.ec2, self.nodes, "i-local")
        self.ec2.attach_network_interface.assert_called_once_with(
            NetworkInterfaceId="eni-11", DeviceIndex=1, InstanceId="i-local")
        self.volume.update(Attachments=[], State="available")
        with self.assertRaises(RuntimeError):
            runtime.attach_disk(self.ec2, self.nodes[1], "i-local")
        self.ec2.attach_volume.assert_called_once_with(
            VolumeId="vol-11", InstanceId="i-local", Device="/dev/sdf")

    def test_reject_busy_wrong_unencrypted_or_ephemeral_volume(self):
        for change in (dict(InstanceId="i-other"), dict(State="attaching"), dict(DeleteOnTermination=True)):
            self.volume["Attachments"] = [{**self.attachment, **change}]
            with self.assertRaises(RuntimeError):
                runtime.attach_disk(self.ec2, self.nodes[1], "i-local")
        self.volume["Attachments"] = [self.attachment]
        for change in (dict(VolumeId="vol-12"), dict(Encrypted=False)):
            self.ec2.describe_volumes.return_value = {"Volumes": [{**self.volume, **change}]}
            with self.assertRaises(RuntimeError):
                runtime.attach_disk(self.ec2, self.nodes[1], "i-local")
        self.ec2.attach_volume.assert_not_called()

    @patch.object(runtime, "output")
    @patch.object(runtime.subprocess, "run")
    def test_never_format_a_recognized_or_ambiguous_disk(self, run, output):
        run.return_value = Mock(returncode=0, stdout="xfs", stderr="")
        self.assertFalse(runtime.initialize_if_blank("/dev/test"))
        for rc, text, error in [(0, "ext4", ""), (8, "", ""), (2, "", "failed"), (2, "", "")]:
            run.return_value = Mock(returncode=rc, stdout=text, stderr=error)
            output.return_value = "gpt"
            with self.assertRaises(RuntimeError):
                runtime.initialize_if_blank("/dev/test")
        self.assertTrue(all(c.args[0][0] == "blkid" for c in run.call_args_list))

    @patch.object(runtime, "output", side_effect=["", "4096", "", "4096"])
    @patch.object(runtime.subprocess, "run")
    def test_format_requires_successful_full_zero_check(self, run, output):
        empty = Mock(returncode=2, stderr="")
        run.side_effect = [empty, subprocess.CalledProcessError(1, "cmp"), empty, None, None]
        with self.assertRaises(subprocess.CalledProcessError):
            runtime.initialize_if_blank("/dev/test")
        self.assertEqual(run.call_count, 2)
        self.assertTrue(runtime.initialize_if_blank("/dev/test"))
        self.assertEqual(run.call_args_list[-2].args[0], ["cmp", "-n", "4096", "/dev/test", "/dev/zero"])
        self.assertEqual(run.call_args.args[0], ["mkfs.xfs", "/dev/test"])

    def test_existing_filesystem_requires_original_member_marker(self):
        with tempfile.TemporaryDirectory() as folder:
            marker = Path(folder) / ".member"
            with self.assertRaises(RuntimeError):
                runtime.check_owner(marker, "node-1", False)
            runtime.check_owner(marker, "node-1", True)
            runtime.check_owner(marker, "node-1", False)
            with self.assertRaises(RuntimeError):
                runtime.check_owner(marker, "node-2", False)
            with self.assertRaises(FileExistsError):
                runtime.check_owner(marker, "node-2", True)
            self.assertEqual(marker.read_text(), "node-1")

    def test_authentication_contract(self):
        auth = dict(admin="a" * 32, monitor="b" * 32, logger="c" * 32, keyfile="d" * 128)
        runtime.validate_auth(auth)
        for change in [dict(admin=auth["logger"]), dict(monitor="a\nPASSWORD=x"), dict(keyfile="short")]:
            with self.assertRaises(ValueError):
                runtime.validate_auth({**auth, **change})
