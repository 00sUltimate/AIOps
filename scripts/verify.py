"""Check the intended ECS revision and the public ALB after Terraform apply."""
import json
import re
import subprocess
import time


def check_service(response, revision):
    services = response.get("services", [])
    if response.get("failures") or len(services) != 1:
        raise SystemExit("ECS service not found.")
    service = services[0]
    deployments = service.get("deployments", [])
    if (len(deployments) != 1 or deployments[0]["status"] != "PRIMARY"
            or deployments[0].get("rolloutState") != "COMPLETED"
            or service["desiredCount"] < 1
            or service["runningCount"] != service["desiredCount"]
            or service["pendingCount"] != 0):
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
    response = subprocess.check_output(
        ["aws", "ecs", "describe-services", "--region", "ap-northeast-2",
         "--cluster", compute["cluster_name"], "--services", compute["service_name"],
         "--output", "json", "--no-cli-pager"], text=True
    )
    check_service(json.loads(response), compute["task_definition_arn"])
    check_health(compute["alb_dns_name"], compute["health_path"])
    if compute.get("https_host"):
        check_health(compute["https_host"], compute["health_path"], https=True)
        print("Public HTTPS health check passed.")
    print("Expected ECS revision is stable. ALB returned HTTP 200.")
