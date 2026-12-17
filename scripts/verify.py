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


def check_health(host, path):
    if (not re.fullmatch(r"[a-zA-Z0-9-]+\.ap-northeast-2\.elb\.amazonaws\.com", host)
            or not re.fullmatch(r"/[a-zA-Z0-9_./-]*", path)):
        raise SystemExit("Invalid Seoul ALB endpoint.")
    for attempt in range(6):
        result = subprocess.run(
            ["curl", "--disable", "--silent", "--show-error", "--max-time", "8",
             "--output", "/dev/null", "--write-out", "%{http_code}", f"http://{host}{path}"],
            text=True, stdout=subprocess.PIPE,
        )
        if result.returncode == 0 and result.stdout == "200":
            return
        if attempt < 5:
            time.sleep(5)
    raise SystemExit("ALB health check failed. Check the service and restore a known good release.")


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
    print("Expected ECS revision is stable. ALB returned HTTP 200.")
