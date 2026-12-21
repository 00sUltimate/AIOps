#!/usr/bin/python3
"""Keep HAProxy's private backend list in sync with the PostgreSQL ASG."""
import csv
from ipaddress import IPv4Address
import json
import os
from pathlib import Path
import re
import socket
import sys
import time

SETTINGS = Path("/opt/aiops-proxy/settings.json")
POOL = Path("/run/aiops-pool")
SOCKET = "/run/aiops-haproxy/admin.sock"


def configure_pool(secret):
    password = secret["app_password"]
    if not re.fullmatch(r"[A-Za-z0-9_+=./@-]{24,128}", password):
        raise ValueError("Invalid app password format")
    for key, name in (("server_cert", "pool.crt"), ("server_key", "pool.key"),
                      ("postgres_ca", "postgres-ca.crt")):
        (POOL / name).write_text(secret[key])
    (POOL / "users.txt").write_text(f'"app" "{password}"\n')
    (POOL / "pgbouncer.ini").write_text(f"""[databases]
tripadvisor = host=127.0.0.1 port=15432 dbname=tripadvisor
[pgbouncer]
listen_addr = 0.0.0.0
listen_port = 6432
unix_socket_dir =
auth_type = scram-sha-256
auth_file = {POOL}/users.txt
pool_mode = transaction
default_pool_size = 20
server_login_retry = 2
client_tls_sslmode = require
client_tls_cert_file = {POOL}/pool.crt
client_tls_key_file = {POOL}/pool.key
server_tls_sslmode = verify-ca
server_tls_ca_file = {POOL}/postgres-ca.crt
""")


def discover(ec2, settings):
    pages = ec2.get_paginator("describe_instances").paginate(Filters=[
        {"Name": "tag:aws:autoscaling:groupName", "Values": [settings["db_asg"]]},
        {"Name": "instance.group-id", "Values": [settings["db_sg"]]},
        {"Name": "instance-state-name", "Values": ["running"]},
    ])
    return {str(IPv4Address(node["PrivateIpAddress"])) for page in pages
            for group in page["Reservations"] for node in group["Instances"]}


def command(line):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(3)
        sock.connect(SOCKET)
        sock.sendall((line + "\n").encode())
        with sock.makefile() as response:
            return response.read().strip()


def change(line):
    result = command(line)
    if result and not result.startswith(("IP changed from", "no need to change the addr")):
        raise RuntimeError(f"HAProxy rejected {line}: {result}")


def reconcile(addresses):
    # Re-read every time so an HAProxy restart and EC2 IP churn are both handled.
    rows = csv.DictReader(command("show stat").lstrip("# ").splitlines())
    pending = addresses.copy()
    free = []
    for row in rows:
        if row["pxname"] != "postgres" or row["type"] != "2":
            continue
        name = "postgres/" + row["svname"]
        ip = row["addr"].split(":")[0]
        if not row["status"].startswith("MAINT"):
            if ip in pending and not row["status"].startswith("DRAIN"):
                pending.remove(ip)
                continue
            change(f"set server {name} state maint")
            change(f"shutdown sessions server {name}")
        free.append(name)
    for name, ip in zip(free, sorted(pending)):
        change(f"set server {name} addr {ip}")
        # Leaving maintenance sets health to UP. Drain until the initial state is reset.
        change(f"set server {name} state drain")
        change(f"set server {name} health down")
        change(f"set server {name} state ready")


def main():
    import boto3
    from botocore.exceptions import BotoCoreError, ClientError

    settings = json.loads(SETTINGS.read_text())
    if sys.argv[1] == "pool":
        os.umask(0o077)
        client = boto3.client("secretsmanager", region_name=settings["region"],
                              endpoint_url=settings["secrets_url"])
        result = client.get_secret_value(SecretId=settings["secret_arn"])
        configure_pool(json.loads(result["SecretString"]))
        return

    ec2 = boto3.client("ec2", region_name=settings["region"], endpoint_url=settings["ec2_url"])
    while True:
        try:
            reconcile(discover(ec2, settings))
        except (OSError, RuntimeError, BotoCoreError, ClientError) as exc:
            # Existing members continue to be checked via Patroni during API outages.
            print(f"DB discovery retry: {exc}", file=sys.stderr)
        time.sleep(15)


if __name__ == "__main__":
    main()
