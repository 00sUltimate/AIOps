"""Write Prometheus file_sd targets from the metrics tags of EC2 hosts and the ECS tasks of the WAS."""
import json
import os
import re
import subprocess
import sys
import traceback

# 라벨 값은 DockerSource의 알림 규칙과 같아야 한다. node만 호스트 역할로 라벨을 만든다.
EXPORTER_TARGETS = {
    "node": None,
    "postgres": "postgres:main",
    "pgbouncer": "pgbouncer:main",
    "redis": "redis:main",
    "mongodb": "mongodb:main",
    "nginx": "nginx:db-proxy",
}
WAS_METRICS_PORT = 8081
DESCRIBE_TASKS_LIMIT = 100


def aws(*args: str) -> dict:
    """Run a read-only AWS CLI command. The CLI follows list pagination itself."""
    # 응답 없는 호출이 다른 파일의 갱신과 다음 실행을 막지 않게 한다.
    run = subprocess.run(["aws", *args, "--output", "json"], check=True, stdout=subprocess.PIPE, text=True, timeout=20)
    return json.loads(run.stdout)


def write_targets(directory: str, name: str, groups: list) -> None:
    path = os.path.join(directory, f"{name}.yml")
    temporary = f"{path}.tmp"
    with open(temporary, "w", encoding="utf-8") as file:
        json.dump(sorted(groups, key=lambda group: group["targets"]), file, indent=1)
    # Prometheus는 uid 65534로 읽는다.
    os.chmod(temporary, 0o644)
    os.replace(temporary, path)


def host_groups(instance: dict) -> list:
    """Return (exporter, target group) pairs, or raise ValueError when the instance is not usable."""
    tags = {tag["Key"]: tag["Value"] for tag in instance["Tags"]}
    role, address = tags["MetricsRole"], instance.get("PrivateIpAddress")
    entries = tags.get("MetricsTargets", "").split()
    if not (role and address and entries):
        raise ValueError("MetricsRole, MetricsTargets and a private address are required")
    groups = []
    for entry in entries:
        match = re.fullmatch(r"([a-z]+):([0-9]{1,5})", entry)
        if not match or match[1] not in EXPORTER_TARGETS:
            raise ValueError(f"bad MetricsTargets entry {entry!r}")
        name, port = match.groups()
        labels = {"target": f"node:{role}", "role": role} if name == "node" else {"target": EXPORTER_TARGETS[name]}
        groups.append((name, {"targets": [f"{address}:{port}"], "labels": labels}))
    return groups


def discover_hosts(directory: str, vpc_id: str) -> None:
    # 멈춘 호스트도 남겨 대상 없음이 아니라 up == 0으로 보이게 한다.
    response = aws(
        "ec2", "describe-instances", "--filters",
        f"Name=vpc-id,Values={vpc_id}",
        "Name=tag-key,Values=MetricsRole",
        "Name=instance-state-name,Values=running,stopping,stopped",
    )
    files = {name: [] for name in EXPORTER_TARGETS}
    skipped = []
    for reservation in response["Reservations"]:
        for instance in reservation["Instances"]:
            try:
                groups = host_groups(instance)
            except ValueError as error:
                skipped.append(f"{instance['InstanceId']}: {error}")
                continue
            for name, group in groups:
                files[name].append(group)
    for name, groups in files.items():
        write_targets(directory, name, groups)
    if skipped:
        raise ValueError(f"Skipped instances: {'; '.join(skipped)}")


def discover_was(directory: str, cluster: str = "", service: str = "") -> None:
    """Without a cluster the WAS is not deployed and its file stays empty."""
    arns = []
    if cluster:
        arns = aws("ecs", "list-tasks", "--cluster", cluster, "--service-name", service, "--desired-status", "RUNNING")["taskArns"]
    groups = []
    for start in range(0, len(arns), DESCRIBE_TASKS_LIMIT):
        response = aws("ecs", "describe-tasks", "--cluster", cluster, "--tasks", *arns[start:start + DESCRIBE_TASKS_LIMIT])
        # 두 호출 사이에 사라진 태스크 (MISSING) 만 정상이다. CLI는 failures가 있어도 0으로 끝난다.
        failures = [failure for failure in response["failures"] if failure.get("reason") != "MISSING"]
        if failures:
            raise RuntimeError(f"describe-tasks failed: {failures}")
        # 막 배치된 태스크는 아직 주소가 없다. 다음 실행이 잡는다.
        groups += [
            {"targets": [f"{detail['value']}:{WAS_METRICS_PORT}"], "labels": {"target": "ecs:was-api"}}
            for task in response["tasks"]
            for attachment in task["attachments"]
            for detail in attachment["details"]
            if detail["name"] == "privateIPv4Address"
        ]
    write_targets(directory, "was", groups)


def main(directory: str, vpc_id: str, *was: str) -> int:
    """Refresh both sources independently. A failed source keeps its previous files."""
    status = 0
    for discover, args in [(discover_hosts, [vpc_id]), (discover_was, was)]:
        try:
            discover(directory, *args)
        except Exception:
            traceback.print_exc()
            status = 1
    return status


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
