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

    def test_reference_order_is_stable_without_mutating_the_plan(self):
        resource = "module.compute.aws_lb.app[0]"
        zone = {"resource": resource, "attribute": ["zone_id"]}
        dns = {"resource": resource, "attribute": ["dns_name"]}
        plan = {"relevant_attributes": [zone, dns]}
        reviewed = deploy.fingerprint(plan, [])
        self.assertEqual(plan["relevant_attributes"], [zone, dns])
        rerun = deploy.fingerprint({"relevant_attributes": [dns, zone]}, [])
        deploy.require_match(reviewed, rerun, "main-1", "main-1")

    def test_changed_references_and_replacement_order_still_require_review(self):
        ref = {"resource": "module.compute.aws_lb_listener.http[0]",
               "attribute": ["default_action", 0, "type"]}
        plan = {
            "relevant_attributes": [ref],
            "resource_changes": [{"change": {"actions": ["create", "delete"]}}],
        }
        reviewed = deploy.fingerprint(plan, [])
        for changed in (
            dict(plan, relevant_attributes=[]),
            dict(plan, relevant_attributes=[ref, ref]),
            dict(plan, relevant_attributes=[dict(ref, resource="other")]),
            dict(plan, relevant_attributes=[dict(ref, attribute=["type", 0, "default_action"])]),
            dict(plan, resource_changes=[{"change": {"actions": ["delete", "create"]}}]),
        ):
            with self.subTest(changed=changed), self.assertRaises(SystemExit):
                deploy.require_match(reviewed, deploy.fingerprint(changed, []), "main-1", "main-1")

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
