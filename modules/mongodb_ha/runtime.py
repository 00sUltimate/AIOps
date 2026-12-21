"""Bind one permanent member identity and its encrypted EBS disk to this host."""
import json
import os
import re
import shutil
import socket
import subprocess
from pathlib import Path
from urllib.request import Request, urlopen

RUN = Path("/run/mongodb-ha")
DATA = Path("/srv/mongodb-ha")


def claim(ec2, nodes, instance):
    """EC2 grants only one attachment per ENI and per device index. Retry races."""
    interfaces = ec2.describe_network_interfaces(
        NetworkInterfaceIds=[n["eni"] for n in nodes]
    )["NetworkInterfaces"]
    slots = {n["eni"]: n for n in nodes}
    for eni in interfaces:
        attachment = eni.get("Attachment", {})
        if attachment.get("InstanceId") == instance:
            node = slots[eni["NetworkInterfaceId"]]
            if (attachment["DeviceIndex"] != 1 or attachment["Status"] != "attached"
                    or attachment["DeleteOnTermination"] or eni["PrivateIpAddress"] != node["ip"]):
                raise RuntimeError("Member interface not ready or inconsistent")
            return node
    for eni in interfaces:
        if eni["Status"] == "available":
            ec2.attach_network_interface(NetworkInterfaceId=eni["NetworkInterfaceId"],
                                         InstanceId=instance, DeviceIndex=1)
            break
    raise RuntimeError("Retry after EC2 confirms exclusive ENI ownership")


def attach_disk(ec2, node, instance):
    volume = node["volume"]
    info = ec2.describe_volumes(VolumeIds=[volume])["Volumes"][0]
    if info["VolumeId"] != volume or not info["Encrypted"]:
        raise RuntimeError("Invalid data volume")
    attachments = info["Attachments"]
    if info["State"] == "available" and not attachments:
        ec2.attach_volume(VolumeId=volume, InstanceId=instance, Device="/dev/sdf")
        raise RuntimeError("Waiting for data disk attachment")
    if len(attachments) != 1:
        raise RuntimeError("Expected one data disk attachment")
    a = attachments[0]
    if (a["InstanceId"] != instance or a["State"] != "attached" or a["DeleteOnTermination"]
            or a["Device"] != "/dev/sdf"):
        raise RuntimeError("Waiting for the correct persistent disk")


def output(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def device_for(volume):
    serial = volume.replace("-", "")
    disks = [p for p in Path("/sys/block").glob("nvme*n1")
             if (p / "device/serial").read_text().strip() == serial]
    if len(disks) != 1:
        raise RuntimeError("No unique Nitro block device for this volume ID")
    return "/dev/" + disks[0].name


def initialize_if_blank(device):
    # Only a completely zeroed, unpartitioned disk may be initialized.
    probe = subprocess.run(["blkid", "-p", "-s", "TYPE", "-o", "value", device],
                           text=True, capture_output=True)
    if probe.returncode == 0 and probe.stdout.strip() == "xfs":
        return False
    if probe.returncode != 2 or probe.stderr or output("wipefs", "--no-act", "--output", "TYPE", "--noheadings", device):
        raise RuntimeError("Unexpected disk signature or probe error")
    size = int(output("blockdev", "--getsize64", device))
    if size <= 0:
        raise RuntimeError("Invalid block device size")
    subprocess.run(["cmp", "-n", str(size), device, "/dev/zero"], check=True)
    subprocess.run(["mkfs.xfs", device], check=True)
    return True


def mount_data(node):
    device = device_for(node["volume"])
    DATA.mkdir(mode=0o755, exist_ok=True)
    fresh = False
    if not DATA.is_mount():
        if output("lsblk", "-nr", "-o", "MOUNTPOINTS", device):
            raise RuntimeError("Disk already mounted elsewhere")
        fresh = initialize_if_blank(device)
        subprocess.run(["mount", "-t", "xfs", "-o", "nodev,nosuid", device, str(DATA)], check=True)
    if not DATA.is_mount() or DATA.stat().st_dev != os.stat(device).st_rdev:
        raise RuntimeError("Unexpected mounted device")
    check_owner(DATA / ".member", node["host"], fresh)
    DATA.chmod(0o755)
    db = DATA / "db"
    db.mkdir(mode=0o700, exist_ok=True)
    shutil.chown(db, user="mongod", group="mongod")


def check_owner(marker, host, fresh):
    if fresh:
        with marker.open("x") as file:
            file.write(host)
    if not marker.is_file() or marker.read_text() != host:
        raise RuntimeError("Volume belongs to a different member")


def validate_auth(auth):
    values = [auth[key] for key in ("admin", "logger", "monitor")]
    if len(set(values)) != 3 or not all(re.fullmatch("[A-Za-z0-9_-]{24,128}", s) for s in values):
        raise ValueError("Expected three distinct URL-safe passwords")
    if not re.fullmatch("[A-Za-z0-9+/]{64,1022}={0,2}", auth["keyfile"]):
        raise ValueError("Expected a single-line base64 member key")


def client(cfg, service):
    import boto3
    return boto3.client(service, region_name=cfg["region"], endpoint_url=cfg["endpoints"][service])


def instance_id():
    imds = "http://169.254.169.254/latest/"
    token = Request(imds + "api/token", method="PUT", headers={"X-aws-ec2-metadata-token-ttl-seconds": "60"})
    with urlopen(token, timeout=3) as response:
        headers = {"X-aws-ec2-metadata-token": response.read().decode()}
    with urlopen(Request(imds + "meta-data/instance-id", headers=headers), timeout=3) as response:
        return response.read().decode()


def private_file(name, content):
    path = RUN / name
    tmp = RUN / (name + ".tmp")
    tmp.write_text(content)
    tmp.chmod(0o400)
    shutil.chown(tmp, user="mongod", group="mongod")
    tmp.replace(path)


def prepare():
    os.umask(0o077)
    cfg = json.loads(Path("/opt/mongodb-ha/settings.json").read_text())
    ec2 = client(cfg, "ec2")
    instance = instance_id()
    node = claim(ec2, cfg["nodes"], instance)
    with socket.socket() as sock:
        sock.bind((node["ip"], 0))
    if socket.gethostbyname(node["host"]) != node["ip"]:
        raise RuntimeError("Member DNS not ready")
    attach_disk(ec2, node, instance)
    secret = client(cfg, "secretsmanager").get_secret_value(SecretId=cfg["secret"])
    auth = json.loads(secret["SecretString"])
    validate_auth(auth)
    mount_data(node)
    private_file("keyfile", auth.pop("keyfile"))
    private_file("init.json", json.dumps({
        "position": cfg["nodes"].index(node),
        "members": [n["host"] + ":27017" for n in cfg["nodes"]],
        "auth": auth,
    }))
    private_file("host.env", "MEMBER_IP=" + node["ip"] + "\n")
    private_file("exporter.env", "MONGODB_USER=monitor\nMONGODB_PASSWORD=" + auth["monitor"] + "\n")


if __name__ == "__main__":
    prepare()
