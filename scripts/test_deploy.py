import contextlib
import hashlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import deploy


class ReviewTests(unittest.TestCase):
    def test_plan_is_stable_across_review(self):
        original = {"timestamp": "old", "resource_changes": [{"port": 8080}]}
        reviewed = deploy.fingerprint(original, ["bucket=a"])
        rerun = deploy.fingerprint(dict(original, timestamp="new"), ["bucket=a"])
        deploy.require_match(reviewed, rerun, "main-1", "main-1")
        for changed in [deploy.fingerprint(original, ["bucket=b"]),
                        deploy.fingerprint({"resource_changes": []}, ["bucket=a"]), ""]:
            with self.assertRaises(SystemExit):
                deploy.require_match(reviewed, changed, "main-1", "main-1")

    base = {
        "timestamp": "t1",
        "relevant_attributes": [{"resource": "a", "attribute": ["x"]}, {"resource": "b", "attribute": ["y"]}],
        "resource_changes": [{"address": "a", "change": {"actions": ["no-op"]}}],
        "output_changes": {"compute": {"actions": ["no-op"]}},
        "variables": {"region": {"value": "ap-northeast-2"}, "aws_account_id": {"value": "123456789012"}},
        "prior_state": {"values": {"root_module": {}}},
    }

    def test_attribute_order_is_ignored(self):
        reordered = dict(self.base, relevant_attributes=self.base["relevant_attributes"][::-1])
        self.assertEqual(deploy.fingerprint(self.base, ["b"]), deploy.fingerprint(reordered, ["b"]))
        self.assertEqual(deploy.sections(self.base, "k"), deploy.sections(reordered, "k"))

    def test_every_section_counts(self):
        reviewed = deploy.fingerprint(self.base, ["b"])
        self.assertEqual(reviewed, deploy.fingerprint(dict(self.base, timestamp="t2"), ["b"]))
        changes = {
            "resource_changes": [{"address": "a", "change": {"actions": ["update"]}}],
            "output_changes": {"compute": {"actions": ["update"]}},
            "variables": {"region": {"value": "us-east-1"}, "aws_account_id": {"value": "123456789012"}},
            "prior_state": {"values": {"root_module": {"resources": []}}},
            "relevant_attributes": [{"resource": "a", "attribute": ["x"]}],
        }
        for key, value in changes.items():
            with self.subTest(key):
                changed = dict(self.base, **{key: value})
                self.assertNotEqual(reviewed, deploy.fingerprint(changed, ["b"]))
                before, after = deploy.sections(self.base, "k"), deploy.sections(changed, "k")
                self.assertEqual({k for k in before if before[k] != after[k]}, {key})

    def test_input_is_not_modified(self):
        plan = json.loads(json.dumps(dict(self.base, relevant_attributes=self.base["relevant_attributes"][::-1])))
        snapshot = json.dumps(plan)
        deploy.fingerprint(plan, ["b"])
        deploy.sections(plan, "k")
        self.assertEqual(json.dumps(plan), snapshot)

    def test_unexpected_attribute_shapes(self):
        for odd in [None, "text", {"k": 1}, [1, "a", None, {"r": 2}, ["n"]]]:
            with self.subTest(odd):
                plan = dict(self.base, relevant_attributes=odd)
                self.assertNotEqual(deploy.fingerprint(plan, ["b"]), deploy.fingerprint(self.base, ["b"]))
                self.assertIn("relevant_attributes", deploy.sections(plan, "k"))

    def test_section_hashes_are_keyed(self):
        self.assertEqual(deploy.sections(self.base, "k"), deploy.sections(self.base, "k"))
        self.assertNotEqual(deploy.sections(self.base, "k")["variables"], deploy.sections(self.base, "other")["variables"])

    tfvars = json.dumps({"aws_account_id": "123456789012", "region": "ap-northeast-2",
                         "existing_ecr_repository_name": "tripadvisor/was-api", "app_health_path": "/healthz"})

    digest = deploy.fingerprint(base, ["bucket=s", "dynamodb_table=l", "region=ap-northeast-2",
                                       'allowed_account_ids=["123456789012"]'])

    def run_main(self, mode, reviewed, extra=None):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        env = {"GITHUB_REF": "refs/heads/main", "GITHUB_EVENT_NAME": "workflow_dispatch",
               "PROJECT_ACCOUNT": "123456789012", "TFVARS_JSON": self.tfvars,
               "STATE_BUCKET": "s", "LOCK_TABLE": "l", "GITHUB_SHA": "main-1", "REVIEWED_DIGEST": reviewed,
               "GITHUB_STEP_SUMMARY": f"{directory.name}/summary", "GITHUB_OUTPUT": f"{directory.name}/output",
               **(extra or {})}
        self.summary = Path(env["GITHUB_STEP_SUMMARY"])
        protection = json.dumps({"protection_rules": [{"type": "required_reviewers", "reviewers": [{"id": 5}]}]})
        calls = []

        def terraform(*args, capture=False):
            calls.append(args)
            return json.dumps(self.base) if args[0] == "show" else "{}"

        def gh(command, text):
            return protection if command[-1].endswith("aiops-apply") else "main-1\n"

        out = io.StringIO()
        with patch.dict("os.environ", env), patch.object(deploy, "terraform", terraform), \
                patch.object(deploy.subprocess, "check_output", gh), \
                patch.object(deploy, "verify", lambda compute: calls.append(("verify",))), \
                contextlib.redirect_stdout(out):
            try:
                deploy.main(mode)
            except SystemExit as error:
                return out.getvalue(), calls, error
        return out.getvalue(), calls, None

    def test_sections_logged_in_both_modes(self):
        line = "Plan sections: " + ", ".join(f"{k}={v}" for k, v in deploy.sections(self.base, self.tfvars).items())
        unkeyed = hashlib.sha256(json.dumps(self.base["variables"], sort_keys=True).encode()).hexdigest()[:12]
        output, _, error = self.run_main("plan", "")
        self.assertIsNone(error)
        self.assertIn(line, output)
        # public 로그라 변수 값 원문도, 키 없이 대입 확인할 수 있는 해시도 남으면 안 된다.
        self.assertNotIn("123456789012", output)
        self.assertNotIn(unkeyed, output)
        # 불일치로 멈추더라도 구획 줄이 먼저 남아야 두 작업 로그를 비교할 수 있다.
        output, calls, error = self.run_main("apply", "stale")
        self.assertEqual(str(error), "Plan changed. Start a new review.")
        self.assertIn(line, output)
        self.assertNotIn("apply", [c[0] for c in calls])

    def test_destroy_plan(self):
        for extra, destroy in [({}, False), ({"DESTROY": ""}, False), ({"DESTROY": "false"}, False),
                               ({"DESTROY": "true"}, True)]:
            with self.subTest(extra):
                _, calls, error = self.run_main("plan", "", extra)
                self.assertIsNone(error)
                plan = next(c for c in calls if c[0] == "plan")
                self.assertEqual("-destroy" in plan, destroy)
                # 일반 계획의 요약은 변경 전과 바이트 단위로 같아야 한다.
                title = "## Terraform DESTROY main-1" if destroy else "## Terraform main-1"
                self.assertEqual(self.summary.read_text(), f"{title}\n\nPlan SHA-256 `{self.digest}`\n\n")

    def test_destroy_apply(self):
        for value, destroy in [("false", False), ("true", True)]:
            with self.subTest(value):
                _, calls, error = self.run_main("apply", self.digest, {"DESTROY": value})
                self.assertIsNone(error)
                names = [c[0] for c in calls]
                self.assertEqual("-destroy" in calls[names.index("plan")], destroy)
                self.assertIn("apply", names)
                # 삭제 뒤에는 compute 출력이 없어 확인하지 않는다.
                self.assertEqual("verify" in names, not destroy)
        _, calls, error = self.run_main("apply", "stale", {"DESTROY": "true"})
        self.assertEqual(str(error), "Plan changed. Start a new review.")
        self.assertNotIn("apply", [c[0] for c in calls])

    def test_destroy_rejected(self):
        cases = [({"DESTROY": "true", "GITHUB_EVENT_NAME": "push"}, "Destroy needs a manual run."),
                 ({"DESTROY": "yes"}, "Set DESTROY to true or false."),
                 ({"DESTROY": "True"}, "Set DESTROY to true or false.")]
        for extra, message in cases:
            for mode in ("plan", "apply"):
                with self.subTest(extra=extra, mode=mode):
                    _, calls, error = self.run_main(mode, self.digest, extra)
                    self.assertEqual(str(error), message)
                    self.assertEqual(calls, [])

    def test_rejects_stale_ref(self):
        with self.assertRaises(SystemExit):
            deploy.require_match("digest", "digest", "new", "old")

    @patch.dict("os.environ", {"GITHUB_REF": "refs/heads/feature"})
    def test_rejects_other_branches(self):
        with self.assertRaises(SystemExit):
            deploy.main("apply")

    def test_approval_required(self):
        rule = dict(type="required_reviewers", reviewers=[{"id": 5}], prevent_self_review=True)
        deploy.require_approval({"protection_rules": [rule]})
        # 자기 승인 허용은 사용자 결정이라 통과해야 한다.
        deploy.require_approval({"protection_rules": [dict(rule, prevent_self_review=False)]})
        for invalid in [[], [dict(rule, reviewers=[])]]:
            with self.assertRaises(SystemExit):
                deploy.require_approval({"protection_rules": invalid})


class ReleaseTests(unittest.TestCase):
    config = {"existing_ecr_repository_name": "tripadvisor/was-api", "app_health_path": "/healthz"}
    release = {"tag": "a" * 40, "digest": "sha256:" + "b" * 64}

    @patch.dict("os.environ", {"GITHUB_EVENT_NAME": "pull_request"})
    def test_tracked_release(self):
        data = json.loads(Path("env/was-release.auto.tfvars.json").read_text())
        self.assertEqual(set(data), {"was_release"})
        deploy.check_release(self.config, data["was_release"])

    @patch.dict("os.environ", {"GITHUB_EVENT_NAME": "push"})
    def test_only_versioned_backend_images(self):
        deploy.check_release(self.config, self.release)
        for invalid in [None, dict(self.release, tag="latest"), dict(self.release, digest="stale")]:
            with self.assertRaises(SystemExit):
                deploy.check_release(self.config, invalid)
        for invalid in [dict(self.config, app_image_tag="old"),
                        dict(self.config, existing_ecr_repository_name="other")]:
            with self.assertRaises(SystemExit):
                deploy.check_release(invalid, self.release)

    def test_automatic_scope(self):
        def plan(address, actions):
            return {"resource_changes": [{"address": address, "change": {"actions": actions}}]}

        deploy.check_release_scope(plan("module.compute.aws_ecs_service.app[0]", ["update"]))
        deploy.check_release_scope(plan("module.compute.aws_ecs_task_definition.app[0]", ["delete", "create"]))
        for other in [plan("module.compute.aws_lb_listener.https[0]", ["create"]),
                      plan("module.compute.aws_route53_record.was[0]", ["create"]),
                      plan("module.network.aws_vpc.this", ["delete"]),
                      plan("module.compute.aws_ecs_service.app[0]", ["delete", "create"])]:
            with self.assertRaises(SystemExit):
                deploy.check_release_scope(other)

    @patch.dict("os.environ", {"GITHUB_EVENT_NAME": "workflow_dispatch"})
    def test_certificate_is_optional_and_explicit(self):
        deploy.check_release(self.config, self.release)
        deploy.check_release(dict(self.config, was_https_enabled=True), self.release)
        for value in ("false", 1, None):
            with self.assertRaises(SystemExit):
                deploy.check_release(dict(self.config, was_https_enabled=value), self.release)
        with self.assertRaises(SystemExit):
            deploy.check_release(dict(self.config, was_https_enabled=True), None)
        for name in ("invalid name", None, 123):
            with self.assertRaises(SystemExit):
                deploy.check_release(dict(self.config, was_secret_name=name), self.release)
