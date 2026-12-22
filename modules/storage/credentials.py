"""Turn the WAS secret JSON on stdin into a docker --env-file for one storage container."""
import json
import secrets
import sys

# 이미지가 따로 쓰는 계정 이름. 앱 계정이 같으면 권한 · 비밀번호가 섞인다.
RESERVED_USERS = {"postgres", "replicator", "pgmonitor", "pgstats"}


def render(role, db_name, postgres_host, secret):
    if not isinstance(secret, dict):
        raise ValueError("The WAS secret must be a JSON object")
    user, password = secret.get("DB_USERNAME"), secret.get("DB_PASSWORD")
    if not (isinstance(user, str) and user and isinstance(password, str) and password):
        raise ValueError("DB_USERNAME and DB_PASSWORD must be non-empty strings in the WAS secret")
    if any(char in value for value in (user, password) for char in "\r\n\0"):
        raise ValueError("DB_USERNAME and DB_PASSWORD must not contain line breaks")
    if user in RESERVED_USERS:
        raise ValueError("DB_USERNAME must not reuse a reserved database account name")

    # 이미지가 생략을 거부하지만 앱이 쓰지 않는 계정이라 부팅마다 새로 만든다 (첫 초기화 때만 반영된다).
    if role == "postgres":
        env = {
            "PG_ROLE": "primary",
            "POSTGRES_USER": "postgres",
            "POSTGRES_PASSWORD": secrets.token_hex(24),
            "POSTGRES_DB": db_name,
            "REPLICATION_USER": "replicator",
            "REPLICATION_PASSWORD": secrets.token_hex(24),
            "APP_DB_USER": user,
            "APP_DB_PASSWORD": password,
            "MONITOR_DB_USER": "pgmonitor",
            "MONITOR_DB_PASSWORD": secrets.token_hex(24),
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
        sys.stdout.write(render(*sys.argv[1:4], json.load(sys.stdin)))
    except ValueError as error:
        sys.exit(str(error))
