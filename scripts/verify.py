"""Check the intended ECS revision and the public ALB after Terraform apply."""
import json
import re
import subprocess
import time

# Terraform's stability wait can end before ECS marks the rollout COMPLETED, so poll for up to ~5 minutes.
SERVICE_ATTEMPTS = 60


def _found(response):
    return not response.get("failures") and len(response.get("services", [])) == 1


def _stable(service):
    deployments = service.get("deployments", [])
    # 오토 스케일링이 늘린 태스크는 스팟 호스트를 수 분 기다릴 수 있어, 태스크 수 일치가 아니라 배포 상태를 본다.
    return (len(deployments) == 1 and deployments[0]["status"] == "PRIMARY"
            and deployments[0].get("rolloutState") == "COMPLETED"
            and service["desiredCount"] >= 1
            and service["runningCount"] >= 1)


def _in_progress(response):
    # A FAILED rollout will not recover by waiting, so only unfinished ones are retried.
    if not _found(response):
        return False
    service = response["services"][0]
    failed = any(d.get("rolloutState") == "FAILED" for d in service.get("deployments", []))
    return not failed and not _stable(service)


def check_service(response, revision):
    if not _found(response):
        raise SystemExit("ECS service not found.")
    service = response["services"][0]
    deployments = service.get("deployments", [])
    if not _stable(service):
        raise SystemExit("ECS deployment is not stable. Check service events.")
    if service["taskDefinition"] != revision or deployments[0]["taskDefinition"] != revision:
        raise SystemExit("Unexpected ECS revision. Check for a rollback before retrying.")


def check_health(host, path, *, https=False):
    if https:
        if host != "jihodoo.shop":
            raise SystemExit("Unexpected public WAS domain.")
    elif not re.fullmatch(r"[a-zA-Z0-9-]+\.ap-northeast-2\.elb\.amazonaws\.com", host):
        raise SystemExit("Invalid Seoul ALB endpoint.")
    if not re.fullmatch(r"/[a-zA-Z0-9_./-]*", path):
        raise SystemExit("Invalid health path.")
    # Keep certificate validation enabled and allow extra time for the new DNS alias.
    scheme, attempts = ("https", 24) if https else ("http", 6)
    for attempt in range(attempts):
        result = subprocess.run(
            ["curl", "--disable", "--silent", "--show-error", "--max-time", "8",
             "--output", "/dev/null", "--write-out", "%{http_code}", f"{scheme}://{host}{path}"],
            text=True, stdout=subprocess.PIPE,
        )
        if result.returncode == 0 and result.stdout == "200":
            return
        if attempt + 1 < attempts:
            time.sleep(5)
    raise SystemExit(f"Health check failed for {scheme}://{host}{path}. Check the endpoint and service.")


def verify(compute):
    if not compute["cluster_name"]:
        print("WAS disabled. Skipping ECS and ALB checks.")
        return
    for attempt in range(SERVICE_ATTEMPTS):
        response = json.loads(subprocess.check_output(
            ["aws", "ecs", "describe-services", "--region", "ap-northeast-2",
             "--cluster", compute["cluster_name"], "--services", compute["service_name"],
             "--output", "json", "--no-cli-pager"], text=True
        ))
        if not _in_progress(response):
            break
        if attempt + 1 < SERVICE_ATTEMPTS:
            time.sleep(5)
    check_service(response, compute["task_definition_arn"])
    check_health(compute["alb_dns_name"], compute["health_path"])
    if compute.get("https_host"):
        check_health(compute["https_host"], compute["health_path"], https=True)
        print("Public HTTPS health check passed.")
    service = response["services"][0]
    print(f"Expected ECS revision is stable. ALB returned HTTP 200. Tasks: desired={service['desiredCount']} "
          f"running={service['runningCount']} pending={service['pendingCount']}")
