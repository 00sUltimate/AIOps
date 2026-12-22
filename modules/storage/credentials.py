"""Turn the WAS secret JSON on stdin (plus the data secret file for postgres) into a docker --env-file for one storage container."""
import json
import secrets
import sys

# 이미지가 따로 쓰는 계정 이름. 앱 계정이 같으면 권한 · 비밀번호가 섞인다.
RESERVED_USERS = {"postgres", "replicator", "pgmonitor", "pgstats"}


def account_password(data_secret, key):
    value = data_secret.get(key) if isinstance(data_secret, dict) else None
    if not (isinstance(value, str) and value):
        raise ValueError(f"{key} must be a non-empty string in the data secret")
    if any(char in value for char in "\r\n\0"):
        raise ValueError(f"{key} must not contain line breaks")
    return value


def render(role, db_name, postgres_host, secret, data_secret=None):
    if not isinstance(secret, dict):
        raise ValueError("The WAS secret must be a JSON object")
    user, password = secret.get("DB_USERNAME"), secret.get("DB_PASSWORD")
    if not (isinstance(user, str) and user and isinstance(password, str) and password):
        raise ValueError("DB_USERNAME and DB_PASSWORD must be non-empty strings in the WAS secret")
    if any(char in value for value in (user, password) for char in "\r\n\0"):
        raise ValueError("DB_USERNAME and DB_PASSWORD must not contain line breaks")
    if user in RESERVED_USERS:
        raise ValueError("DB_USERNAME must not reuse a reserved database account name")

    # 무작위 값은 이미지가 생략을 거부하지만 호스트 밖에서 쓰지 않는 계정이라 시작할 때마다 새로 만든다.
    if role == "postgres":
        env = {
            "PG_ROLE": "primary",
            "POSTGRES_USER": "postgres",
            "POSTGRES_PASSWORD": secrets.token_hex(24),
            "POSTGRES_DB": db_name,
            "REPLICATION_USER": "replicator",
            "REPLICATION_PASSWORD": account_password(data_secret, "PG_REPLICATION_PASSWORD"),
            "APP_DB_USER": user,
            "APP_DB_PASSWORD": password,
            "MONITOR_DB_USER": "pgmonitor",
            "MONITOR_DB_PASSWORD": account_password(data_secret, "PG_MONITOR_PASSWORD"),
        }
    elif role == "pgbouncer":
        env = {
            "PGBOUNCER_DB_HOST": postgres_host,
            "PGBOUNCER_DB_NAME": db_name,
            "PGBOUNCER_DB_USER": user,
            "PGBOUNCER_DB_PASSWORD": password,
            "PGBOUNCER_STATS_USER": "pgstats",
            "PGBOUNCER_STATS_PASSWORD": secrets.token_hex(24),
        }
    else:
        raise ValueError(f"unknown storage role {role!r}")
    return "".join(f"{key}={value}\n" for key, value in env.items())


if __name__ == "__main__":
    try:
        was_secret, data_secret = json.load(sys.stdin), None
        if len(sys.argv) > 4:
            with open(sys.argv[4], encoding="utf-8") as data_file:
                data_secret = json.load(data_file)
        sys.stdout.write(render(*sys.argv[1:4], was_secret, data_secret))
    except ValueError as error:
        sys.exit(str(error))
