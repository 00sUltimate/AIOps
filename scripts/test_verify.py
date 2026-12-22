import json
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from verify import check_health, check_service, verify


HOST = "was-abc-123.ap-northeast-2.elb.amazonaws.com"


def response(revision):
    return {"services": [{
        "taskDefinition": revision, "desiredCount": 1, "runningCount": 1, "pendingCount": 0,
        "deployments": [{"status": "PRIMARY", "rolloutState": "COMPLETED", "taskDefinition": revision}],
    }]}


class VerifyTests(unittest.TestCase):
    @patch("verify.subprocess.check_output")
    def test_disabled(self, aws):
        verify({"cluster_name": None})
        aws.assert_not_called()

    @patch("verify.check_health")
    @patch("verify.subprocess.check_output", return_value=json.dumps(response("was:4")))
    def test_rollback_is_not_success(self, aws, health):
        config = {"cluster_name": "aiops", "service_name": "was", "task_definition_arn": "was:5",
                  "alb_dns_name": HOST, "health_path": "/healthz"}
        with self.assertRaisesRegex(SystemExit, "rollback"):
            verify(config)
        health.assert_not_called()
        verify(dict(config, task_definition_arn="was:4"))
        health.assert_called_once_with(HOST, "/healthz")

    def test_incomplete_deployment(self):
        incomplete = response("was:5")
        incomplete["services"][0]["pendingCount"] = 1
        for data in [incomplete, {"failures": [{}]}, {"services": []}]:
            with self.assertRaises(SystemExit):
                check_service(data, "was:5")

    @patch("verify.time.sleep")
    @patch("verify.subprocess.run")
    def test_recovers_after_timeout(self, curl, sleep):
        curl.side_effect = [SimpleNamespace(returncode=28, stdout="000"),
                            SimpleNamespace(returncode=0, stdout="200")]
        check_health(HOST, "/healthz")
        sleep.assert_called_once()
        self.assertEqual(curl.call_args.args[0][-1], f"http://{HOST}/healthz")

    @patch("verify.time.sleep")
    @patch("verify.subprocess.run")
    def test_redirect_is_not_healthy(self, curl, sleep):
        curl.return_value = SimpleNamespace(returncode=0, stdout="302")
        with self.assertRaises(SystemExit):
            check_health(HOST, "/healthz")
        self.assertEqual(curl.call_count, 6)

    @patch("verify.subprocess.run")
    @patch("verify.subprocess.check_output", return_value=json.dumps(response("was:4")))
    def test_verified_https_only_after_cutover(self, aws, curl):
        curl.return_value = SimpleNamespace(returncode=0, stdout="200")
        verify({"cluster_name": "aiops", "service_name": "was", "task_definition_arn": "was:4",
                "alb_dns_name": HOST, "health_path": "/healthz", "https_host": "jihodoo.shop"})
        self.assertEqual([c.args[0][-1] for c in curl.call_args_list],
                         [f"http://{HOST}/healthz", "https://jihodoo.shop/healthz"])
        self.assertNotIn("--insecure", curl.call_args.args[0])
        with self.assertRaises(SystemExit):
            check_health("untrusted.example.org", "/healthz", https=True)
        self.assertEqual(curl.call_count, 2)

    @patch("verify.subprocess.run")
    def test_rejects_unexpected_host(self, curl):
        with self.assertRaises(SystemExit):
            check_health("untrusted.example.org", "/healthz")
        curl.assert_not_called()
