import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import bootstrap

ACCOUNT = "123456789012"
ENV = {
    "GITHUB_REF": "refs/heads/main", "PROJECT_ACCOUNT": ACCOUNT, "STATE_BUCKET": "aiops-state",
    "LOCK_TABLE": "aiops-lock", "BOOTSTRAP_TFVARS_JSON": "{}", "REQUEST_APPLY": "false",
}
NOT_FOUND = subprocess.CompletedProcess([], 254, "", "An error occurred (404) when calling the HeadBucket operation: Not Found")
FORBIDDEN = subprocess.CompletedProcess([], 254, "", "An error occurred (403) when calling the HeadBucket operation: Forbidden")
FAILED = subprocess.CompletedProcess([], 1, "", "")


PROTECTED = {"protection_rules": [
    {"type": "required_reviewers", "reviewers": [{"id": 5}], "prevent_self_review": True}]}


class Runner:
    """Records commands and the override file at each call.

    Each keyword holds results returned in order; the last one repeats."""

    def __init__(self, **outcomes):
        self.outcomes = outcomes
        self.calls = []
        self.overrides = []

    def __call__(self, command, **_):
        self.calls.append(command)
        override = bootstrap.OVERRIDE
        self.overrides.append(override.read_text() if override.exists() else None)
        name = self.name(command)
        queue = self.outcomes.get(name)
        if queue:
            return queue.pop(0) if len(queue) > 1 else queue[0]
        stdout = {"show": json.dumps({"resource_changes": []}), "gh": json.dumps(PROTECTED)}.get(name, "")
        return subprocess.CompletedProcess(command, 0, stdout, "")

    @staticmethod
    def name(command):
        if command[0] == "gh":
            return "gh"
        return "migrate" if "-migrate-state" in command else command[2].replace("-", "_")

    def ran(self, name):
        return [c for c in self.calls if self.name(c) == name]

    def override_at(self, name):
        return [o for c, o in zip(self.calls, self.overrides) if self.name(c) == name]

    def option(self, name, flag):
        command = self.ran(name)[0]
        return command[command.index(flag) + 1]


class Base(unittest.TestCase):
    def setUp(self):
        directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.state = directory / "terraform.tfstate"
        self.override = directory / "backend_override.tf"
        self.enterContext(patch.object(bootstrap, "LOCAL_STATE", self.state))
        self.enterContext(patch.object(bootstrap, "OVERRIDE", self.override))
        self.enterContext(patch.object(bootstrap.time, "sleep"))

    def run_main(self, runner, **env):
        with patch.dict("os.environ", dict(ENV, **env)), \
                patch.object(bootstrap.subprocess, "run", runner):
            bootstrap.main()


class StateTests(Base):
    def detect(self, runner):
        with patch.object(bootstrap.subprocess, "run", runner):
            return bootstrap.state_of("aiops-state", ACCOUNT)

    def test_missing_bucket_is_first(self):
        self.assertEqual(self.detect(Runner(head_bucket=[NOT_FOUND])), "first")

    def test_bucket_and_state_is_remote(self):
        runner = Runner()
        self.assertEqual(self.detect(runner), "remote")
        self.assertTrue(all(c[-2:] == ["--expected-bucket-owner", ACCOUNT] for c in runner.calls))

    def test_bucket_without_state_fails(self):
        with self.assertRaises(SystemExit):
            self.detect(Runner(head_object=[NOT_FOUND]))

    def test_forbidden_bucket_fails(self):
        for runner in [Runner(head_bucket=[FORBIDDEN]), Runner(head_object=[FORBIDDEN])]:
            with self.assertRaises(SystemExit):
                self.detect(runner)


class InputTests(unittest.TestCase):
    def test_separate_loadtest_bucket(self):
        inputs = {"loadtest_bucket_name": "k6-bucket", "loadtest_create_provider": True}
        self.assertEqual(bootstrap.inputs(inputs, ACCOUNT, "state", "table")["loadtest_bucket_name"], "k6-bucket")
        for invalid in ({"loadtest_bucket_name": "state"}, {"loadtest_create_provider": True},
                        {"loadtest_create_provider": "false"}):
            with self.assertRaises(SystemExit):
                bootstrap.inputs(invalid, ACCOUNT, "state", "table")

    def test_variables_are_the_only_source(self):
        merged = bootstrap.inputs({"state_bucket_name": "b", "tags": {"a": "b"}}, ACCOUNT, "b", "t")
        self.assertEqual(merged, {"region": "ap-northeast-2", "state_bucket_name": "b",
                                  "lock_table_name": "t", "tags": {"a": "b"}})
        github = {"account_id": "210987654321", "plan_policy_arn": "p", "apply_policy_arn": "a"}
        for invalid in [{"state_bucket_name": "other"}, {"lock_table_name": "other"},
                        {"region": "us-east-1"}, {"unknown": 1}, [], {"github_actions": github},
                        {"github_actions": dict(github, account_id=ACCOUNT, immutable_subjet=False)},
                        {"github_actions": []}, {"tags": {"a": 1}}, {"tags": ["a"]}]:
            with self.assertRaises(SystemExit):
                bootstrap.inputs(invalid, ACCOUNT, "b", "t")
        bootstrap.inputs({"github_actions": dict(github, account_id=ACCOUNT, create_provider=True,
                                                 immutable_subject=False)}, ACCOUNT, "b", "t")

    def test_recovery_addresses_include_instance_keys(self):
        state = {"resources": [
            {"mode": "managed", "type": "aws_iam_role", "name": "github",
             "instances": [{"index_key": "plan"}, {"index_key": "apply"}]},
            {"mode": "managed", "type": "aws_dynamodb_table", "name": "lock", "instances": [{}]},
            {"mode": "data", "type": "aws_iam_openid_connect_provider", "name": "github",
             "instances": [{"index_key": 0}]},
        ]}
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "terraform.tfstate"
            path.write_text(json.dumps(state))
            with patch.object(bootstrap, "LOCAL_STATE", path):
                self.assertEqual(bootstrap.addresses(), [
                    'aws_iam_role.github["plan"]', 'aws_iam_role.github["apply"]',
                    "aws_dynamodb_table.lock", "data.aws_iam_openid_connect_provider.github[0]"])

    @patch.dict("os.environ", dict(ENV, GITHUB_REF="refs/heads/feature"))
    def test_rejects_other_branches(self):
        with self.assertRaises(SystemExit):
            bootstrap.main()


class FlowTests(Base):
    def test_apply_requires_protected_environment(self):
        rule = PROTECTED["protection_rules"][0]
        for rules in [[], [dict(rule, prevent_self_review=False)], [dict(rule, reviewers=[])]]:
            reply = subprocess.CompletedProcess([], 0, json.dumps({"protection_rules": rules}), "")
            runner = Runner(gh=[reply])
            with self.assertRaises(SystemExit):
                self.run_main(runner, REQUEST_APPLY="true")
            self.assertEqual([Runner.name(c) for c in runner.calls], ["gh"])
            self.assertTrue(runner.ran("gh")[0][2].endswith("/environments/aiops-bootstrap"))
        runner = Runner(gh=[FAILED])
        with self.assertRaises(SystemExit):
            self.run_main(runner, REQUEST_APPLY="true")
        self.assertEqual(len(runner.calls), 1)

    def test_first_plan_only_creates_nothing(self):
        runner = Runner(head_bucket=[NOT_FOUND])
        self.run_main(runner)
        self.assertEqual(len(runner.ran("plan")), 1)
        self.assertFalse(runner.ran("apply") or runner.ran("migrate") or runner.ran("put_object"))
        self.assertFalse(runner.ran("gh"))
        self.assertFalse(any(a.startswith("-backend-config") for a in runner.ran("init")[0]))
        self.assertIn('backend "local"', runner.override_at("init")[0] or "")
        self.assertFalse(self.override.exists())

    def test_first_apply_migrates_and_rechecks(self):
        runner = Runner(head_bucket=[NOT_FOUND])
        self.run_main(runner, REQUEST_APPLY="true")
        self.assertEqual(len(runner.ran("migrate")), 1)
        self.assertIn('backend "local"', runner.override_at("apply")[0] or "")
        self.assertEqual(runner.override_at("migrate"), [None])
        self.assertIn("-force-copy", runner.ran("migrate")[0])
        self.assertIn("-detailed-exitcode", runner.ran("plan")[1])
        self.assertFalse(any(a.startswith("-lock=") for c in runner.calls for a in c))
        self.assertFalse(runner.ran("put_object") or self.override.exists())

    def test_first_apply_fails_when_migrated_plan_changes(self):
        changed = subprocess.CompletedProcess([], 2, "", "")
        runner = Runner(head_bucket=[NOT_FOUND], plan=[subprocess.CompletedProcess([], 0, "", ""), changed])
        with self.assertRaises(SystemExit):
            self.run_main(runner, REQUEST_APPLY="true")

    def test_failed_migration_saves_state(self):
        self.state.write_text('{"resources": []}')
        runner = Runner(head_bucket=[NOT_FOUND], migrate=[FAILED])
        with self.assertRaises(SystemExit):
            self.run_main(runner, REQUEST_APPLY="true")
        self.assertEqual(len(runner.ran("migrate")), bootstrap.MIGRATE_ATTEMPTS)
        self.assertEqual(runner.override_at("migrate"), [None] * bootstrap.MIGRATE_ATTEMPTS)
        self.assertEqual(runner.option("put_object", "--body"), str(self.state))
        self.assertEqual(runner.option("put_object", "--bucket"), "aiops-state")
        self.assertEqual(runner.option("put_object", "--expected-bucket-owner"), ACCOUNT)
        self.assertEqual(runner.option("put_object", "--server-side-encryption"), "AES256")
        key = runner.option("put_object", "--key")
        self.assertNotEqual(key, bootstrap.KEY)
        self.assertTrue(key.startswith("bootstrap/recovery/"))

    def test_partial_apply_keeps_state(self):
        self.state.write_text(json.dumps({"resources": [
            {"mode": "managed", "type": "aws_iam_role", "name": "github",
             "instances": [{"index_key": "plan"}]}]}))
        runner = Runner(head_bucket=[NOT_FOUND], apply=[FAILED], migrate=[FAILED], put_object=[FAILED])
        with self.assertRaises(SystemExit), patch("sys.stderr") as stderr:
            self.run_main(runner, REQUEST_APPLY="true")
        self.assertEqual(len(runner.ran("migrate")), bootstrap.MIGRATE_ATTEMPTS)
        self.assertEqual(len(runner.ran("put_object")), 1)
        logged = "".join(str(c.args[0]) for c in stderr.write.call_args_list)
        self.assertIn('aws_iam_role.github["plan"]', logged)

    def test_partial_apply_migrates_when_possible(self):
        runner = Runner(head_bucket=[NOT_FOUND], apply=[FAILED])
        with self.assertRaises(SystemExit):
            self.run_main(runner, REQUEST_APPLY="true")
        self.assertEqual(len(runner.ran("migrate")), 1)
        self.assertFalse(runner.ran("put_object"))

    def test_remote_applies_reviewed_plan(self):
        runner = Runner()
        self.run_main(runner, REQUEST_APPLY="true")
        self.assertIn(f'-backend-config=allowed_account_ids=["{ACCOUNT}"]', runner.ran("init")[0])
        plan_file = next(a.removeprefix("-out=") for a in runner.ran("plan")[0] if a.startswith("-out="))
        self.assertEqual(runner.ran("apply")[0][-1], plan_file)
        self.assertFalse(runner.ran("migrate") or self.override.exists())

    def test_remote_plan_only_does_not_apply(self):
        runner = Runner()
        self.run_main(runner)
        self.assertEqual(len(runner.ran("plan")), 1)
        self.assertFalse(runner.ran("apply") or runner.ran("gh"))


if __name__ == "__main__":
    unittest.main()
