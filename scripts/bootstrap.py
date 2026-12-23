"""Plan bootstrap on main. On request, apply it and keep its state in the bucket it creates."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from deploy import required

REGION = "ap-northeast-2"
KEY = "bootstrap/terraform.tfstate"
OVERRIDE = Path("bootstrap/backend_override.tf")
LOCAL_STATE = Path("bootstrap/terraform.tfstate")
INPUTS = {"region", "state_bucket_name", "lock_table_name", "tags", "github_actions",
          "loadtest_bucket_name", "loadtest_create_provider"}
# bootstrap/variables.tf 의 github_actions object 속성. Terraform 은 모르는 속성을 조용히 버린다.
GITHUB_INPUTS = {"account_id", "plan_policy_arn", "apply_policy_arn", "create_provider", "immutable_subject"}
MIGRATE_ATTEMPTS = 3


def require_approval(environment):
    # deploy.require_approval 과 같은 판정. 그쪽은 메시지에 aiops-apply 가 박혀 있다.
    for rule in environment.get("protection_rules", []):
        if (rule["type"] == "required_reviewers" and rule.get("reviewers")
                and rule.get("prevent_self_review")):
            return
    raise SystemExit("Configure required reviewers and prevent self-review on aiops-bootstrap.")


def inputs(config, account, bucket, table):
    if not isinstance(config, dict) or not set(config) <= INPUTS:
        raise SystemExit(f"BOOTSTRAP_TFVARS_JSON accepts only {sorted(INPUTS)}.")
    tags = config.get("tags", {})
    if not isinstance(tags, dict) or not all(isinstance(v, str) for v in tags.values()):
        raise SystemExit("tags in BOOTSTRAP_TFVARS_JSON must map names to strings.")
    github = config.get("github_actions")
    if github is not None and (not isinstance(github, dict) or not set(github) <= GITHUB_INPUTS):
        raise SystemExit(f"github_actions accepts only {sorted(GITHUB_INPUTS)}.")
    # env CD 가 읽는 값과 bootstrap 이 만드는 값이 갈라지지 않도록 Variables 가 단일 출처다.
    fixed = {"region": REGION, "state_bucket_name": bucket, "lock_table_name": table}
    for name, value in fixed.items():
        if config.get(name, value) != value:
            raise SystemExit(f"{name} in BOOTSTRAP_TFVARS_JSON differs from the repository Variables.")
    if github is not None and github.get("account_id") != account:
        raise SystemExit("github_actions.account_id must match PROJECT_ACCOUNT.")
    if config.get("loadtest_bucket_name") == bucket:
        raise SystemExit("Use a separate bucket for k6 bundles.")
    if not isinstance(config.get("loadtest_create_provider", False), bool):
        raise SystemExit("loadtest_create_provider must be a boolean.")
    if config.get("loadtest_create_provider") and (not config.get("loadtest_bucket_name") or github is not None):
        raise SystemExit("Use loadtest_create_provider only for standalone k6 OIDC setup.")
    return {**config, **fixed}


def found(account, *args):
    result = subprocess.run(["aws", "s3api", *args, "--expected-bucket-owner", account],
                            capture_output=True, text=True)
    if result.returncode == 0:
        return True
    if "(404)" in result.stderr:
        return False
    # 403 은 남의 버킷이거나 권한 부족이다. 없다고 읽으면 남의 이름으로 재생성을 계획한다.
    raise SystemExit(f"aws s3api {args[0]} failed ({result.returncode}): {result.stderr.strip()}")


def state_of(bucket, account):
    if not found(account, "head-bucket", "--bucket", bucket):
        return "first"
    if found(account, "head-object", "--bucket", bucket, "--key", KEY):
        return "remote"
    raise SystemExit(f"The state bucket exists without {KEY}. "
                     "Restore the state before planning (docs/bootstrap.md).")


def terraform(*args, capture=False, codes=(0,)):
    command = ["terraform", "-chdir=bootstrap", *args]
    result = subprocess.run(command, text=True, stdout=subprocess.PIPE if capture else None)
    if result.returncode not in codes:
        raise SystemExit(f"terraform {args[0]} failed ({result.returncode})")
    return result


def plan(variables, saved):
    # deploy.py 와 같이 상세 계획은 public 로그에 남기지 않고 주소와 작업만 보인다.
    terraform("plan", "-input=false", "-lock-timeout=2m", "-no-color",
              f"-var-file={variables}", f"-out={saved}", capture=True)
    shown = json.loads(terraform("show", "-json", str(saved), capture=True).stdout)
    for change in shown.get("resource_changes", []):
        actions = change["change"]["actions"]
        if actions != ["no-op"]:
            print(f"{change['address']}: {', '.join(actions)}")


def addresses():
    state = json.loads(LOCAL_STATE.read_text(encoding="utf-8"))
    found_addresses = []
    for r in state.get("resources", []):
        prefix = (r["module"] + "." if "module" in r else "") + ("data." if r["mode"] == "data" else "")
        base = f"{prefix}{r['type']}.{r['name']}"
        # count · for_each 인스턴스는 키까지 있어야 import 에 쓸 수 있다.
        keys = [i.get("index_key") for i in r.get("instances", [])] or [None]
        found_addresses += [base if k is None else f"{base}[{json.dumps(k)}]" for k in keys]
    return found_addresses


def keep_state(backend, bucket, account):
    """Called once apply has started. True when the state reached KEY."""
    for attempt in range(1, MIGRATE_ATTEMPTS + 1):
        try:
            OVERRIDE.unlink(missing_ok=True)
            terraform("init", "-input=false", "-lockfile=readonly",
                      "-migrate-state", "-force-copy", *backend)
            print(f"State migrated to s3://{bucket}/{KEY}")
            return True
        except SystemExit as error:
            print(f"State migration attempt {attempt} failed: {error}", file=sys.stderr)
            if attempt < MIGRATE_ATTEMPTS:
                time.sleep(10)
    if not LOCAL_STATE.exists():
        print("Terraform wrote no local state.", file=sys.stderr)
        return False
    # public 저장소라 artifact · 로그 대신 버킷의 별도 키에 둔다.
    recovery = f"bootstrap/recovery/{os.environ.get('GITHUB_RUN_ID', 'local')}.tfstate"
    result = subprocess.run(
        ["aws", "s3api", "put-object", "--bucket", bucket, "--key", recovery,
         "--body", str(LOCAL_STATE), "--server-side-encryption", "AES256",
         "--expected-bucket-owner", account],
        stdout=subprocess.DEVNULL,
    )
    if result.returncode == 0:
        print(f"Local state saved to s3://{bucket}/{recovery}. "
              "Restore it as described in docs/bootstrap.md.", file=sys.stderr)
        return False
    print(f"Could not save the local state ({result.returncode}). Resources in it: "
          f"{', '.join(addresses()) or 'none'}. Recover them as described in docs/bootstrap.md.",
          file=sys.stderr)
    return False


def first(variables, saved, apply, backend, bucket, account):
    OVERRIDE.write_text('terraform {\n  backend "local" {}\n}\n', encoding="utf-8")
    try:
        terraform("init", "-input=false", "-lockfile=readonly")
        terraform("validate")
        plan(variables, saved)
        if not apply:
            return
        try:
            terraform("apply", "-input=false", str(saved))
        except BaseException:
            # 일부만 만들고 실패해도 runner 와 함께 state 를 잃지 않는다.
            keep_state(backend, bucket, account)
            raise
        if not keep_state(backend, bucket, account):
            raise SystemExit("Bootstrap resources exist but their state is not in the bucket.")
        check = terraform("plan", "-input=false", "-lock-timeout=2m", "-no-color",
                          "-detailed-exitcode", f"-var-file={variables}",
                          capture=True, codes=(0, 2))
        if check.returncode:
            raise SystemExit("Plan after state migration is not empty.")
    finally:
        OVERRIDE.unlink(missing_ok=True)


def main():
    if required("GITHUB_REF") != "refs/heads/main":
        raise SystemExit("Only main can bootstrap.")
    apply = os.environ.get("REQUEST_APPLY") == "true"
    if apply:
        # 관리자급 정적 키로 적용하므로 deploy.py 와 같이 승인 보호부터 확인한다.
        protection = subprocess.run(
            ["gh", "api", "repos/{owner}/{repo}/environments/aiops-bootstrap"],
            stdout=subprocess.PIPE, text=True,
        )
        if protection.returncode:
            raise SystemExit(f"gh api failed ({protection.returncode})")
        require_approval(json.loads(protection.stdout))
    account = required("PROJECT_ACCOUNT")
    if not re.fullmatch(r"[0-9]{12}", account):
        raise SystemExit("Invalid project account")
    bucket, table = required("STATE_BUCKET"), required("LOCK_TABLE")
    config = inputs(json.loads(required("BOOTSTRAP_TFVARS_JSON")), account, bucket, table)
    backend = [f"-backend-config={v}" for v in (
        f"bucket={bucket}", f"dynamodb_table={table}",
        f"region={REGION}", f'allowed_account_ids=["{account}"]',
    )]
    mode = state_of(bucket, account)
    print(f"Bootstrap state: {mode}")
    with tempfile.TemporaryDirectory() as directory:
        variables = Path(directory) / "inputs.tfvars.json"
        variables.write_text(json.dumps(config), encoding="utf-8")
        saved = Path(directory) / "bootstrap.tfplan"
        if mode == "first":
            first(variables, saved, apply, backend, bucket, account)
            return
        terraform("init", "-input=false", "-lockfile=readonly", *backend)
        terraform("validate")
        plan(variables, saved)
        if apply:
            terraform("apply", "-input=false", "-lock-timeout=2m", str(saved))


if __name__ == "__main__":
    main()
