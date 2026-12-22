"""Inspect only AWS metadata. Never send resource identifiers or raw CLI output to public logs."""
import json
import os
from pathlib import Path
import subprocess

REGION = "ap-northeast-2"


def query(*args):
    try:
        result = subprocess.run(
            ["aws", *args, "--region", REGION, "--output", "json", "--no-cli-pager"],
            capture_output=True, text=True, timeout=45,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode:
        if any(code in result.stderr for code in (
            "(NoSuchEntity)", "(ResourceNotFoundException)", "(RepositoryNotFoundException)",
            "(ImageNotFoundException)", "(404)", "(NoSuchBucket)",
        )):
            return {}
        return None
    try:
        return json.loads(result.stdout or "{}")
    except json.JSONDecodeError:
        return None


def show(label, response, test=bool):
    status = "unknown" if response is None else ("yes" if test(response) else "no")
    print(f"{label}: {status}")


def state(account):
    response = query("s3api", "list-buckets")
    if response is None:
        print("State bucket discovery: unknown")
        return
    buckets = [item["Name"] for item in response.get("Buckets", [])
               if any(part in item["Name"] for part in ("aiops", "tfstate"))]
    if len(buckets) > 10:
        print("Too many candidate buckets. Check manually.")
        return
    print(f"Candidate state bucket count: {len(buckets)}")
    for position, name in enumerate(buckets, 1):
        for label, key in (("bootstrap", "bootstrap/terraform.tfstate"),
                           ("environment", "aiops/terraform.tfstate")):
            show(f"Bucket {position} {label} state", query(
                "s3api", "head-object", "--bucket", name, "--key", key,
                "--expected-bucket-owner", account))


def main():
    identity = query("sts", "get-caller-identity")
    if not identity or not identity.get("Account"):
        raise SystemExit("Cannot verify the AWS caller.")
    account = identity["Account"]
    if account != os.environ.get("PROJECT_ACCOUNT"):
        raise SystemExit("PROJECT_ACCOUNT missing or different. No inventory checks ran.")
    print("Project account matches.")
    state(account)
    show("Default state lock table", query(
        "dynamodb", "describe-table", "--table-name", "aiops-tfstate-lock"))
    show("Other candidate lock tables", query("dynamodb", "list-tables"),
         lambda data: any(name != "aiops-tfstate-lock" and "lock" in name.lower()
                          and ("aiops" in name.lower() or "tfstate" in name.lower())
                          for name in data.get("TableNames", [])))
    prefix = f"arn:aws:iam::{account}:"
    show("GitHub OIDC provider", query(
        "iam", "get-open-id-connect-provider", "--open-id-connect-provider-arn",
        prefix + "oidc-provider/token.actions.githubusercontent.com"))
    for role in ("plan", "apply"):
        show(f"Terraform {role} role", query(
            "iam", "get-role", "--role-name", "aiops-terraform-" + role))
    for policy in ("read", "provision"):
        show(f"Default {policy} policy", query(
            "iam", "get-policy", "--policy-arn", prefix + "policy/aiops-" + policy))
    show("Public zone", query("route53", "list-hosted-zones"),
         lambda data: any(zone["Name"] == "jihodoo.shop." and not zone["Config"]["PrivateZone"]
                          for zone in data.get("HostedZones", [])))
    show("Issued certificate", query(
        "acm", "list-certificates", "--certificate-statuses", "ISSUED", "--includes",
        "keyTypes=RSA_2048,RSA_3072,RSA_4096,EC_prime256v1,EC_secp384r1,EC_secp521r1"),
         lambda data: any(cert["DomainName"] == "jihodoo.shop" and cert["Type"] == "AMAZON_ISSUED"
                          for cert in data.get("CertificateSummaryList", [])))
    show("Existing WAS ALB", query("elbv2", "describe-load-balancers"),
         lambda data: any(lb["LoadBalancerName"].startswith("was-") and lb["Type"] == "application"
                          for lb in data.get("LoadBalancers", [])))
    show("Default WAS secret metadata", query(
        "secretsmanager", "describe-secret", "--secret-id", "aiops/was"))
    release = json.loads(Path("env/was-release.auto.tfvars.json").read_text())["was_release"]
    if release:
        show("Reviewed WAS image matches", query(
            "ecr", "describe-images", "--repository-name", "tripadvisor/was-api",
            "--image-ids", "imageTag=" + release["tag"]),
            lambda data: any(image["imageDigest"] == release["digest"]
                             for image in data.get("imageDetails", [])))


if __name__ == "__main__":
    main()
