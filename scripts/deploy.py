"""Plan on main. Apply a fresh, matching plan only after the environment gate."""
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

from verify import verify


def required(name):
    value = os.environ.get(name, "").strip()
    if not value:
        raise SystemExit(f"Missing {name}")
    return value


def fingerprint(plan, backend):
    # The time of planning changes while a review is pending.
    stable = {k: v for k, v in plan.items() if k != "timestamp"}
    # Terraform can enumerate the same references in a different order.
    # Sort whole references only. The steps inside an attribute path are ordered.
    if stable.get("relevant_attributes"):
        stable["relevant_attributes"] = sorted(
            stable["relevant_attributes"], key=lambda ref: json.dumps(ref, sort_keys=True)
        )
    return hashlib.sha256(json.dumps([backend, stable], sort_keys=True).encode()).hexdigest()


def require_match(reviewed, current, head, commit):
    if not reviewed or reviewed != current:
        raise SystemExit("Plan changed. Start a new review.")
    if head != commit:
        raise SystemExit("main changed. Start a new review.")


def terraform(*args, capture=False):
    command = ["terraform", "-chdir=env", *args]
    result = subprocess.run(command, text=True, stdout=subprocess.PIPE if capture else None)
    if result.returncode:
        raise SystemExit(f"terraform {args[0]} failed ({result.returncode})")
    return result.stdout


def review(plan, digest):
    with open(required("GITHUB_STEP_SUMMARY"), "a", encoding="utf-8") as summary:
        print(f"## Terraform {required('GITHUB_SHA')}\n\nPlan SHA-256 `{digest}`\n", file=summary)
        for change in plan.get("resource_changes", []):
            actions = change["change"]["actions"]
            if actions != ["no-op"]:
                print(f"- `{change['address']}` — {', '.join(actions)}", file=summary)
    with open(required("GITHUB_OUTPUT"), "a", encoding="utf-8") as output:
        print(f"digest={digest}", file=output)


def require_approval(environment):
    for rule in environment.get("protection_rules", []):
        if rule["type"] == "required_reviewers" and rule.get("reviewers"):
            return
    raise SystemExit("Configure required reviewers on aiops-apply.")


def check_release(config, release):
    if "was_release" in config:
        raise SystemExit("Set was_release only in the reviewed release file.")
    if not isinstance(config.get("was_https_enabled", False), bool):
        raise SystemExit("Set was_https_enabled to a JSON boolean.")
    if config.get("was_https_enabled") and release is None:
        raise SystemExit("HTTPS needs a reviewed WAS release.")
    secret = config.get("was_secret_name", "aiops/was")
    if not isinstance(secret, str) or not re.fullmatch(r"[a-zA-Z0-9/_+=.@-]{1,512}", secret):
        raise SystemExit("Use a Secrets Manager name for was_secret_name.")
    if release is None:
        if os.environ.get("GITHUB_EVENT_NAME") == "push":
            raise SystemExit("Automatic deployment needs a release.")
        return
    if (not isinstance(release, dict)
            or not re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", str(release.get("tag")))
            or not re.fullmatch(r"sha256:[0-9a-f]{64}", str(release.get("digest")))
            or config.get("existing_ecr_repository_name") != "tripadvisor/was-api"
            or config.get("app_image_tag") is not None
            or config.get("app_health_path") != "/healthz"
            or config.get("app_port", 8080) != 8080):
        raise SystemExit("Check WAS release, repository, port, health path and null app_image_tag.")


def check_release_scope(plan):
    allowed = {
        "module.compute.aws_ecs_task_definition.app[0]": [["delete", "create"], ["create", "delete"]],
        "module.compute.aws_ecs_service.app[0]": [["update"]],
    }
    for resource in plan.get("resource_changes", []):
        actions = resource["change"]["actions"]
        if actions in (["no-op"], ["read"]):
            continue
        if actions not in allowed.get(resource["address"], []):
            raise SystemExit("Non-release changes detected. Review them in a manual run.")


def main(mode):
    if mode not in ("plan", "apply") or required("GITHUB_REF") != "refs/heads/main":
        raise SystemExit("Only main can deploy.")
    if mode == "apply" or os.environ.get("REQUEST_APPLY") == "true":
        protection = subprocess.check_output(
            ["gh", "api", "repos/{owner}/{repo}/environments/aiops-apply"], text=True
        )
        require_approval(json.loads(protection))
    account = required("PROJECT_ACCOUNT")
    if not re.fullmatch(r"[0-9]{12}", account):
        raise SystemExit("Invalid project account")
    region = "ap-northeast-2"
    config = json.loads(required("TFVARS_JSON"))
    if config.get("aws_account_id") != account or config.get("region") != region:
        raise SystemExit("Check the project account and Seoul region in TFVARS_JSON.")
    release = json.loads(Path("env/was-release.auto.tfvars.json").read_text())["was_release"]
    check_release(config, release)
    backend = [
        f"bucket={required('STATE_BUCKET')}", f"dynamodb_table={required('LOCK_TABLE')}",
        f"region={region}", f'allowed_account_ids=["{account}"]',
    ]
    with tempfile.TemporaryDirectory() as directory:
        variables = Path(directory) / "inputs.tfvars.json"
        variables.write_text(json.dumps(config), encoding="utf-8")
        saved = Path(directory) / "pending.tfplan"
        terraform("init", "-input=false", "-lockfile=readonly",
                  *[f"-backend-config={v}" for v in backend])
        terraform("validate")
        terraform("plan", "-input=false", "-lock-timeout=2m", "-no-color",
                  f"-var-file={variables}", f"-out={saved}", capture=True)
        plan = json.loads(terraform("show", "-json", str(saved), capture=True))
        if os.environ.get("GITHUB_EVENT_NAME") == "push":
            check_release_scope(plan)
        digest = fingerprint(plan, backend)
        if mode == "plan":
            review(plan, digest)
            return
        head = subprocess.check_output(
            ["gh", "api", "repos/{owner}/{repo}/commits/main", "--jq", ".sha"], text=True
        ).strip()
        require_match(required("REVIEWED_DIGEST"), digest, head, required("GITHUB_SHA"))
        terraform("apply", "-input=false", "-lock-timeout=2m", str(saved))
        verify(json.loads(terraform("output", "-json", "compute", capture=True)))


if __name__ == "__main__":
    main(sys.argv[1])
