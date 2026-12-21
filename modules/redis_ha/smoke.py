"""Run only in a disposable Linux container with Redis 7.4 and Python 3."""
import os
import secrets
import subprocess
import tempfile
import time
from pathlib import Path
from unittest.mock import patch

import runtime

IPS = ["127.0.0.2", "127.0.0.3", "127.0.0.4"]
GROUP = "aiops-redis"
AUTH = {k: secrets.token_hex(16) for k in ("cache", "replication", "sentinel", "monitor", "discovery", "metrics")}
PROCESSES = {}


def config(ip):
    return dict(ip=ip, nodes=[dict(ip=h) for h in IPS], group=GROUP, auth=AUTH)


def launch(root, ip, service, initial=False):
    path = root / ip
    path.mkdir(exist_ok=True)
    runtime.RUN = runtime.STATE = path

    def spawn(binary, *args):
        with (path / (service + ".log")).open("ab") as log:
            PROCESSES[ip, service] = subprocess.Popen(args, stdout=log, stderr=log)

    with patch.object(runtime, "claim", return_value=initial), patch.object(os, "execlp", spawn):
        runtime.start(config(ip), service)


def stop(ip, service):
    proc = PROCESSES.pop((ip, service))
    proc.kill()
    proc.wait(timeout=5)


def wait_for(label, check, timeout=50):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        for key, process in PROCESSES.items():
            if process.poll() is not None:
                raise RuntimeError(f"{key} exited with {process.returncode}")
        try:
            if check():
                return
        except (subprocess.SubprocessError, RuntimeError):
            pass
        time.sleep(0.4)
    raise RuntimeError("Timed out waiting for " + label)


def data(ip, *args):
    return runtime.command(ip, 6379, "default", AUTH["cache"], *args)[0]


def sentinel(ip, action):
    return runtime.command(ip, 26379, "discovery", AUTH["discovery"], "SENTINEL", action, GROUP)


def ready(primary):
    for ip in IPS:
        if sentinel(ip, "get-master-addr-by-name") != [primary, "6379"]:
            return False
        if not sentinel(ip, "ckquorum")[0].startswith("OK 3"):
            return False
        # A synchronized replica may not have been discovered by Sentinel yet.
        if runtime.health(config(ip)) != (True, True):
            return False
        info = runtime.command(ip, 6379, "default", AUTH["cache"], "INFO", "replication")
        expected = ["role:master", "connected_slaves:2"] if ip == primary else [
            "role:slave", "master_host:" + primary, "master_link_status:up", "master_sync_in_progress:0"
        ]
        if not all(field in info for field in expected):
            return False
    return True


def write_read(ip):
    return (data(ip, "SET", "place", "ok", "EX", "60") == "OK"
            and data(ip, "GET", "place") == "ok" and 0 < int(data(ip, "TTL", "place")) <= 60)


def exercise(root):
    primary = IPS[0]
    for ip in IPS:
        launch(root, ip, "sentinel", True)
    launch(root, primary, "data", True)
    wait_for("bootstrap", lambda: runtime.consensus(config(primary)) == primary and data(primary, "PING") == "PONG")
    for ip in IPS[1:]:
        launch(root, ip, "data")
    wait_for("replication", lambda: ready(primary) and write_read(primary))
    assert "NOAUTH" in subprocess.check_output(["redis-cli", "-h", primary, "PING"], text=True)
    assert "NOAUTH" in subprocess.check_output(["redis-cli", "-h", primary, "-p", "26379", "PING"], text=True)
    assert "NOPERM" in data(primary, "FLUSHALL")
    assert "NOPERM" in sentinel(primary, "failover")[0]
    print("PASS authentication, ACLs, quorum, SET EX / GET / TTL and replication", flush=True)

    stop(primary, "sentinel")
    assert runtime.consensus(config(primary)) == primary
    launch(root, primary, "sentinel")
    wait_for("persisted Sentinel configuration", lambda: ready(primary))
    print("PASS single Sentinel restart with persisted state", flush=True)

    start = time.monotonic()
    stop(primary, "data")
    try:
        with patch.object(runtime, "claim", return_value=False):
            runtime.upstream(config(primary))
    except RuntimeError:
        pass
    else:
        raise AssertionError("Empty primary restart allowed")

    def restored():
        new = runtime.consensus(config(primary))
        return new != primary and write_read(new)

    wait_for("failover", restored)
    elected = runtime.consensus(config(primary))
    print(f"PASS automatic failover and writes after {time.monotonic() - start:.1f}s", flush=True)
    launch(root, primary, "data")
    wait_for("old primary as replica", lambda: ready(elected))
    assert "READONLY" in data(primary, "SET", "place", "bad")
    print(f"PASS old primary rejoined read-only after {time.monotonic() - start:.1f}s total", flush=True)

    for node in [n for n in IPS if n != elected]:
        stop(node, "data")
        stop(node, "sentinel")
        (root / node / "sentinel.conf").unlink()
        launch(root, node, "sentinel")
        launch(root, node, "data")
        wait_for("replacement", lambda: ready(elected))
    print("PASS consecutive replica replacements with fresh Sentinel IDs", flush=True)

    # Simulate losing all processes and local state on the current primary.
    # EC2 API attachment and ASG timing are outside this test.
    start = time.monotonic()
    stop(elected, "sentinel")
    stop(elected, "data")
    (root / elected / "sentinel.conf").unlink()
    wait_for("two surviving voters", lambda: runtime.consensus(config(elected)) != elected)
    survivor = runtime.consensus(config(elected))
    wait_for("writes on new primary", lambda: write_read(survivor))
    print(f"PASS primary and Sentinel loss, writes after {time.monotonic() - start:.1f}s", flush=True)
    launch(root, elected, "sentinel")
    launch(root, elected, "data")
    elected = survivor
    wait_for("primary host replacement", lambda: ready(elected))

    for node in IPS:
        if node != elected:
            stop(node, "sentinel")
    wait_for("quorum loss", lambda: "NOQUORUM" in sentinel(elected, "ckquorum")[0])
    assert not runtime.health(config(elected))[0]
    stop(elected, "data")
    time.sleep(12)
    assert all(data(ip, "ROLE") == "slave" for ip in IPS if ip != elected)
    print("PASS no promotion without a majority", flush=True)


if __name__ == "__main__":
    os.umask(0o077)
    runtime.validate_auth(AUTH)
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        try:
            exercise(root)
        except Exception:
            for path in root.glob("*/*.log"):
                log = path.read_text()[-360:]
                for value in AUTH.values():
                    log = log.replace(value, "***")
                print(path, log)
            raise
        finally:
            for key in list(PROCESSES):
                stop(*key)
