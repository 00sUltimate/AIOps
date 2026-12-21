#!/usr/bin/python3
"""Render local service configuration on boot. No secret values in user data."""
import json
import os
from pathlib import Path
import re
import shutil
import sys
import urllib.request

RUN = Path("/run/postgres-ha")
BASE = Path("/opt/postgres-ha")
DATA = "/var/lib/postgresql/patroni"


def instance_identity():
    base = "http://169.254.169.254/latest/"
    req = urllib.request.Request(base + "api/token", method="PUT",
                                 headers={"X-aws-ec2-metadata-token-ttl-seconds": "60"})
    with urllib.request.urlopen(req, timeout=3) as response:
        token = response.read().decode()
    req = urllib.request.Request(base + "dynamic/instance-identity/document",
                                 headers={"X-aws-ec2-metadata-token": token})
    with urllib.request.urlopen(req, timeout=3) as response:
        identity = json.load(response)
    return identity["instanceId"], identity["privateIp"]


def patroni_config(settings, secret, node, ip):
    creds = {
        "superuser": {"username": "postgres", "password": secret["postgres_password"]},
        "replication": {"username": "replicator", "password": secret["replication_password"],
                        "sslmode": "require"},
    }
    return {
        "scope": settings["scope"],
        "name": node,
        "restapi": {
            "listen": "0.0.0.0:8008", "connect_address": f"{ip}:8008",
            "authentication": {"username": "patroni", "password": secret["api_password"]},
        },
        "etcd3": {
            "hosts": settings["etcd_hosts"], "protocol": "https",
            "cacert": str(RUN / "etcd-ca.pem"), "cert": str(RUN / "etcd.pem"),
            "key": str(RUN / "etcd.key"),
        },
        "bootstrap": {
            "dcs": {
                "synchronous_mode": True, "synchronous_mode_strict": True,
                "synchronous_node_count": 1,
                "postgresql": {"use_pg_rewind": True, "use_slots": True},
            },
            "initdb": [{"encoding": "UTF8"}, "data-checksums"],
            "post_bootstrap": str(BASE / "configure.py") + " init-app",
        },
        "postgresql": {
            "listen": "0.0.0.0:5432", "connect_address": f"{ip}:5432",
            "data_dir": DATA, "bin_dir": "/usr/lib/postgresql/16/bin",
            "authentication": creds,
            "parameters": {
                "password_encryption": "scram-sha-256",
                "unix_socket_directories": str(RUN / "socket"),
                "ssl": "on", "ssl_cert_file": str(RUN / "postgres.crt"),
                "ssl_key_file": str(RUN / "postgres.key"),
            },
            "pg_hba": [
                "local all postgres peer",
                "host all postgres 127.0.0.1/32 scram-sha-256",
                "host tripadvisor app 127.0.0.1/32 scram-sha-256",
                f"hostssl replication replicator {settings['cidr']} scram-sha-256",
                f"hostssl all postgres {settings['cidr']} scram-sha-256",
            ],
        },
    }


def init_app():
    # Patroni runs this as postgres once on the initial leader, before sync replicas join.
    import psycopg2
    from psycopg2.extensions import encrypt_password

    password = (RUN / "app.password").read_text()
    conn = psycopg2.connect(host=str(RUN / "socket"), dbname="postgres", user="postgres",
                            options="-c synchronous_commit=local")
    conn.autocommit = True
    with conn.cursor() as cur:
        verifier = encrypt_password(password, "app", conn, algorithm="scram-sha-256")
        cur.execute("CREATE ROLE app LOGIN PASSWORD %s", (verifier,))
        cur.execute("CREATE DATABASE tripadvisor OWNER app")
    conn.close()


def write_private(name, content, owner="postgres"):
    if not isinstance(content, str) or not content:
        raise ValueError(f"Missing value for {name}")
    tmp = RUN / (name + ".new")
    tmp.write_text(content)
    tmp.chmod(0o600)
    shutil.chown(tmp, owner, owner)
    tmp.replace(RUN / name)


def render(settings, secret, node, ip):
    for field in ("postgres_password", "replication_password", "api_password", "app_password"):
        if not re.fullmatch(r"[A-Za-z0-9_+=./@-]{24,128}", secret[field]):
            raise ValueError(f"Invalid password format for {field}")
    for filename, key in [("etcd-ca.pem", "etcd_ca"), ("etcd.pem", "etcd_cert"),
                          ("etcd.key", "etcd_key")]:
        write_private(filename, secret[key])
    for owner in ("postgres", "pgbouncer"):
        write_private(owner + ".crt", secret["server_cert"], owner)
        write_private(owner + ".key", secret["server_key"], owner)
    write_private("app.password", secret["app_password"])
    write_private("users.txt", f'"app" "{secret["app_password"]}"\n', "pgbouncer")
    write_private("pgbouncer.ini", f"""[databases]
tripadvisor = host=127.0.0.1 port=5432 dbname=tripadvisor
[pgbouncer]
listen_addr = 0.0.0.0
listen_port = 6432
unix_socket_dir =
auth_type = scram-sha-256
auth_file = {RUN}/users.txt
pool_mode = transaction
client_tls_sslmode = require
client_tls_cert_file = {RUN}/pgbouncer.crt
client_tls_key_file = {RUN}/pgbouncer.key
""", "pgbouncer")
    write_private("patroni.json", json.dumps(patroni_config(settings, secret, node, ip)))


def configure():
    import boto3

    os.umask(0o077)
    RUN.mkdir(exist_ok=True)
    RUN.chmod(0o711)
    (RUN / "socket").mkdir(exist_ok=True)
    shutil.chown(RUN / "socket", "postgres", "postgres")
    settings = json.loads((BASE / "settings.json").read_text())
    client = boto3.client("secretsmanager", region_name=settings["region"],
                          endpoint_url=settings["endpoint"])
    result = client.get_secret_value(SecretId=settings["secret_arn"])
    render(settings, json.loads(result["SecretString"]), *instance_identity())


if __name__ == "__main__":
    if sys.argv[1:2] == ["init-app"]:
        init_app()
    else:
        configure()
