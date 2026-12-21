import json
from pathlib import Path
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
        for invalid in [[], [dict(rule, prevent_self_review=False)], [dict(rule, reviewers=[])]]:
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

    @patch.dict("os.environ", {
        "GITHUB_REF": "refs/heads/main",
        "PROJECT_ACCOUNT": "123456789012",
        "TFVARS_JSON": json.dumps({
            "aws_account_id": "123456789012",
            "region": "ap-northeast-2",
            "dockersource_release_tags": {"redis": "a" * 40},
        }),
        "REQUEST_APPLY": "false",
    })
    def test_dockersource_tags_cannot_be_overridden_from_secret(self):
        with self.assertRaisesRegex(SystemExit, "Set dockersource_release_tags only"):
            deploy.main("plan")

    def test_automatic_scope(self):
        def plan(address, actions):
            return {"resource_changes": [{"address": address, "change": {"actions": actions}}]}

        deploy.check_release_scope(plan("module.compute.aws_ecs_service.app[0]", ["update"]))
        deploy.check_release_scope(plan("module.compute.aws_ecs_task_definition.app[0]", ["delete", "create"]))
        for other in [plan("module.network.aws_vpc.this", ["delete"]),
                      plan('module.dockersource.aws_ssm_association.rollout["monitoring"]', ["create"]),
                      plan("module.compute.aws_ecs_service.app[0]", ["delete", "create"])]:
            with self.assertRaises(SystemExit):
                deploy.check_release_scope(other)
