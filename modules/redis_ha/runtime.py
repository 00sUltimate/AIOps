"""Single AZ Redis node startup. Redis and Sentinel restart independently."""
import json
import os
import re
import socket
import subprocess
import sys
from collections import Counter
from pathlib import Path
from urllib.request import Request, urlopen

RUN = Path("/run/redis-ha")
STATE = Path("/var/lib/redis-ha")
SETTINGS = Path("/opt/redis-ha/settings.json")


def attach(ec2, nodes, instance):
    # Device index 1 and each ENI are exclusive, including concurrent launches.
    interfaces = ec2.describe_network_interfaces(
        NetworkInterfaceIds=[n["id"] for n in nodes]
    )["NetworkInterfaces"]
    for eni in interfaces:
        if eni.get("Attachment", {}).get("InstanceId") == instance:
            return eni["PrivateIpAddress"]
    for eni in interfaces:
        if eni["Status"] == "available":
            ec2.attach_network_interface(
                NetworkInterfaceId=eni["NetworkInterfaceId"], InstanceId=instance, DeviceIndex=1
            )
            return eni["PrivateIpAddress"]
    raise RuntimeError("Waiting for a free Redis interface")


def client(cfg, service):
    import boto3
    return boto3.client(service, region_name=cfg["region"], endpoint_url=cfg["endpoints"].get(service))


def claim(cfg, key):
    db = client(cfg, "dynamodb")
    try:
        db.put_item(
            TableName=cfg["table"],
            Item={"cluster": {"S": key}, "owner": {"S": cfg["instance"]}},
            ConditionExpression="attribute_not_exists(#key)",
            ExpressionAttributeNames={"#key": "cluster"},
        )
        return True
    except db.exceptions.ConditionalCheckFailedException:
        return False


def write(path, content):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(content)
    tmp.replace(path)


def prepare():
    cfg = json.loads(SETTINGS.read_text())
    imds = "http://169.254.169.254/latest/"
    token = Request(imds + "api/token", method="PUT", headers={"X-aws-ec2-metadata-token-ttl-seconds": "60"})
    with urlopen(token, timeout=3) as response:
        headers = {"X-aws-ec2-metadata-token": response.read().decode()}
    with urlopen(Request(imds + "meta-data/instance-id", headers=headers), timeout=3) as response:
        cfg["instance"] = response.read().decode()
    cfg["ip"] = attach(client(cfg, "ec2"), cfg["nodes"], cfg["instance"])
    with socket.socket() as sock:
        sock.bind((cfg["ip"], 0))  # Wait for amazon-ec2-net-utils to configure the ENI.
    secret = client(cfg, "secretsmanager").get_secret_value(SecretId=cfg["secret"])
    cfg["auth"] = json.loads(secret["SecretString"])
    validate_auth(cfg["auth"])
    write(RUN / "config.json", json.dumps(cfg))
    write(RUN / "exporter.env", "REDIS_ADDR=redis://" + cfg["ip"] + ":6379\n"
          "REDIS_USER=metrics\nREDIS_PASSWORD=" + cfg["auth"]["metrics"] + "\n")


def validate_auth(auth):
    names = ("cache", "replication", "monitor", "sentinel", "discovery", "metrics")
    if not all(re.fullmatch("[A-Za-z0-9_-]{24,128}", auth[n]) for n in names) or len(
        {auth[n] for n in names}
    ) != len(names):
        raise ValueError("Expected six distinct URL-safe Redis credentials")


def command(ip, port, user, password, *args):
    result = subprocess.run(
        ["redis-cli", "--raw", "-h", ip, "-p", str(port), "--user", user, *args],
        env={**os.environ, "REDISCLI_AUTH": password}, timeout=2,
        capture_output=True, text=True, check=True,
    )
    return result.stdout.splitlines()


def consensus(cfg, exclude_self=False):
    votes = Counter()
    hosts = {n["ip"] for n in cfg["nodes"]}
    for host in hosts:
        if exclude_self and host == cfg["ip"]:
            continue
        try:
            reply = command(host, 26379, "discovery", cfg["auth"]["discovery"],
                            "SENTINEL", "get-master-addr-by-name", cfg["group"])
            if len(reply) == 2 and reply[0] in hosts and reply[1] == "6379":
                votes[reply[0]] += 1
        except subprocess.SubprocessError:
            continue
    for host, count in votes.items():
        if count >= 2:
            return host
    raise RuntimeError("No Sentinel majority for this Redis group")


def health(cfg):
    """Report local quorum and whether Sentinel knows two synchronized peers."""
    def query(action):
        return command(cfg["ip"], 26379, "discovery", cfg["auth"]["discovery"],
                       "SENTINEL", action, cfg["group"])

    try:
        quorum = query("ckquorum")[:1]
        replicas = query("replicas")
    except subprocess.SubprocessError:
        return False, False
    linked = sum(k == "master-link-status" and v == "ok" for k, v in zip(replicas, replicas[1:]))
    return bool(quorum and quorum[0].startswith("OK ")), linked == 2


def upstream(cfg):
    if cfg["ip"] == cfg["nodes"][0]["ip"] and claim(cfg, "initial-primary"):
        return None
    host = consensus(cfg)
    if host == cfg["ip"]:
        raise RuntimeError("Waiting for promotion of a surviving replica")
    role = command(host, 6379, "monitor", cfg["auth"]["monitor"], "ROLE")
    if role[:1] != ["master"]:
        raise RuntimeError("Elected primary is not ready")
    return host


def redis_config(cfg, primary):
    ip, auth = cfg["ip"], cfg["auth"]
    return f"""bind {ip}
port 6379
dir {RUN}
save ""
appendonly no
maxmemory 256mb
maxmemory-policy allkeys-lfu
replica-read-only yes
replica-announce-ip {ip}
replica-announce-port 6379
min-replicas-to-write 1
min-replicas-max-lag 10
masteruser replication
masterauth {auth['replication']}
user default on >{auth['cache']} ~* -@all +ping +hello +client|setname +client|setinfo +select +get +mget +set +setex +psetex +del +unlink +exists +ttl +pttl +expire +pexpire +role +info
user replication on >{auth['replication']} -@all +ping +psync +replconf
user monitor on >{auth['monitor']} &__sentinel__:hello -@all +multi +slaveof +replicaof +ping +exec +subscribe +config|rewrite +role +publish +info +client|setname +client|kill +script|kill
user metrics on >{auth['metrics']} -@all +ping +info +role +client|list +client|setname +config|get +slowlog|len +latency|latest +memory|stats
""" + (f"replicaof {primary} 6379\n" if primary else "")


def sentinel_config(cfg, primary):
    ip, auth, group = cfg["ip"], cfg["auth"], cfg["group"]
    return f"""bind {ip}
port 26379
dir {STATE}
sentinel announce-ip {ip}
sentinel announce-port 26379
sentinel monitor {group} {primary} 6379 2
sentinel down-after-milliseconds {group} 5000
sentinel failover-timeout {group} 60000
sentinel parallel-syncs {group} 1
sentinel auth-user {group} monitor
sentinel auth-pass {group} {auth['monitor']}
sentinel sentinel-user default
sentinel sentinel-pass {auth['sentinel']}
user default on >{auth['sentinel']} ~* &* +@all
user discovery on >{auth['discovery']} -@all +ping +hello +client|setname +client|setinfo +role +info +sentinel|get-master-addr-by-name +sentinel|master +sentinel|masters +sentinel|replicas +sentinel|slaves +sentinel|sentinels +sentinel|ckquorum
"""


def start(cfg, service):
    if service == "sentinel":
        path = STATE / "sentinel.conf"
        if not path.exists():
            first = claim(cfg, "sentinel-" + cfg["ip"])
            seed = cfg["nodes"][0]["ip"] if first else consensus(cfg, exclude_self=True)
            write(path, sentinel_config(cfg, seed))
        return os.execlp("redis-server", "redis-server", str(path), "--sentinel")
    if service == "data":
        path = RUN / "redis.conf"
        write(path, redis_config(cfg, upstream(cfg)))
        return os.execlp("redis-server", "redis-server", str(path))
    raise ValueError("Unknown service")


if __name__ == "__main__":
    os.umask(0o077)
    if sys.argv[1] == "prepare":
        prepare()
    elif sys.argv[1] == "metrics":
        quorum, replicas = health(json.loads((RUN / "config.json").read_text()))
        os.umask(0o022)
        write(Path("/var/lib/redis-ha-metrics/sentinel.prom"),
              f"aiops_redis_sentinel_quorum {int(quorum)}\n"
              f"aiops_redis_sentinel_replicas_ready {int(replicas)}\n")
    else:
        start(json.loads((RUN / "config.json").read_text()), sys.argv[1])
