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
