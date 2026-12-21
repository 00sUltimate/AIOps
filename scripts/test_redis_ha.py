import subprocess
import unittest
from unittest.mock import Mock, patch

from modules.redis_ha import runtime


class RedisTests(unittest.TestCase):
    def setUp(self):
        self.hosts = ["10.42.32.10", "10.42.32.11", "10.42.32.12"]
        self.cfg = {
            "ip": self.hosts[0], "nodes": [{"ip": ip} for ip in self.hosts],
            "group": "test-redis", "auth": {"monitor": "a", "discovery": "b"},
            "table": "test", "instance": "i-1"
        }

    def test_attachment_is_idempotent_and_never_steals(self):
        ec2 = Mock()
        nodes = [{"id": "eni-1"}, {"id": "eni-2"}]
        interfaces = [
            {"NetworkInterfaceId": "eni-1", "Attachment": {"InstanceId": "i-other"}, "Status": "in-use"},
            {"NetworkInterfaceId": "eni-2", "PrivateIpAddress": self.hosts[1], "Status": "available"},
        ]
        ec2.describe_network_interfaces.return_value = {"NetworkInterfaces": interfaces}
        self.assertEqual(runtime.attach(ec2, nodes, "i-1"), self.hosts[1])
        ec2.attach_network_interface.assert_called_once_with(NetworkInterfaceId="eni-2", InstanceId="i-1", DeviceIndex=1)
        interfaces[1].update(Status="in-use", Attachment={"InstanceId": "i-1"})
        self.assertEqual(runtime.attach(ec2, nodes, "i-1"), self.hosts[1])
        with self.assertRaises(RuntimeError):
            runtime.attach(ec2, nodes, "i-new")
        self.assertEqual(ec2.attach_network_interface.call_count, 1)

    @patch.object(runtime, "client")
    def test_one_empty_start_even_after_ip_reuse(self, factory):
        db = factory.return_value
        db.exceptions.ConditionalCheckFailedException = FileExistsError
        db.put_item.side_effect = [None, FileExistsError(), TimeoutError()]
        self.assertIsNone(runtime.upstream(self.cfg))
        self.assertEqual(db.put_item.call_args.kwargs["ConditionExpression"], "attribute_not_exists(#key)")
        with patch.object(runtime, "consensus", return_value=self.hosts[0]):
            with self.assertRaises(RuntimeError):
                runtime.upstream(self.cfg)
        with self.assertRaises(TimeoutError):
            runtime.upstream(self.cfg)

    @patch.object(runtime, "command")
    def test_require_matching_votes_and_live_primary(self, cli):
        self.cfg["ip"] = self.hosts[2]
        vote = [self.hosts[1], "6379"]
        offline = subprocess.TimeoutExpired("redis-cli", 2)
        for votes in [
            [vote, [self.hosts[0], "6379"], offline],
            [["192.0.2.1", "6379"]] * 3,
            [vote, vote, offline, ["slave"]],
        ]:
            cli.side_effect = votes
            with self.assertRaises(RuntimeError):
                runtime.upstream(self.cfg)
        cli.side_effect = [vote, offline, vote, ["master"]]
        self.assertEqual(runtime.upstream(self.cfg), self.hosts[1])

    def test_reject_invalid_secret_before_config_render(self):
        auth = {key: str(i) * 32 for i, key in enumerate(
            ("cache", "replication", "monitor", "sentinel", "discovery", "metrics"))}
        runtime.validate_auth(auth)
        for bad in [auth["monitor"], "short", auth["cache"] + "\nport 0"]:
            with self.assertRaises(ValueError):
                runtime.validate_auth(dict(auth, cache=bad))
