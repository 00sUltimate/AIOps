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

    @patch("verify.time.sleep")
    @patch("verify.check_health")
    @patch("verify.subprocess.check_output", return_value=json.dumps(response("was:4")))
    def test_rollback_is_not_success(self, aws, health, sleep):
        config = {"cluster_name": "aiops", "service_name": "was", "task_definition_arn": "was:5",
                  "alb_dns_name": HOST, "health_path": "/healthz"}
        with self.assertRaisesRegex(SystemExit, "rollback"):
            verify(config)
        health.assert_not_called()
        verify(dict(config, task_definition_arn="was:4"))
        health.assert_called_once_with(HOST, "/healthz")

    def test_incomplete_deployment(self):
        incomplete = response("was:5")
        incomplete["services"][0]["deployments"][0]["rolloutState"] = "IN_PROGRESS"
        for data in [incomplete, {"failures": [{}]}, {"services": []}]:
            with self.assertRaises(SystemExit):
                check_service(data, "was:5")

    CONFIG = {"cluster_name": "aiops", "service_name": "was", "task_definition_arn": "was:5",
              "alb_dns_name": HOST, "health_path": "/healthz"}

    @patch("verify.time.sleep")
    @patch("verify.subprocess.check_output")
    def test_missing_service_is_not_retried(self, aws, sleep):
        for data in [{"services": []}, {"services": [], "failures": [{}]}]:
            aws.reset_mock()
            aws.return_value = json.dumps(data)
            with self.assertRaisesRegex(SystemExit, "ECS service not found."):
                verify(self.CONFIG)
            aws.assert_called_once()
            sleep.assert_not_called()

    def test_zero_desired_is_not_stable(self):
        empty = response("was:5")
        empty["services"][0].update(desiredCount=0, runningCount=0, pendingCount=0)
        with self.assertRaisesRegex(SystemExit, "not stable"):
            check_service(empty, "was:5")

    @patch("verify.check_health")
    @patch("verify.time.sleep")
    @patch("verify.subprocess.check_output")
    def test_scaling_after_completed_rollout_passes(self, aws, sleep, health):
        for running, pending in ((1, 2), (2, 0), (4, 0)):  # 확장 대기, 확장 중, 재균형·축소 중
            data = response("was:5")
            data["services"][0].update(desiredCount=3, runningCount=running, pendingCount=pending)
            aws.return_value = json.dumps(data)
            verify(self.CONFIG)
        self.assertEqual(aws.call_count, 3)
        sleep.assert_not_called()

    def test_no_running_task_is_not_stable(self):
        for state in ("COMPLETED", "IN_PROGRESS", "FAILED", None):
            data = response("was:5")
            data["services"][0].update(runningCount=0, pendingCount=1)
            data["services"][0]["deployments"][0]["rolloutState"] = state
            with self.assertRaisesRegex(SystemExit, "not stable"):
                check_service(data, "was:5")

    def test_zero_desired_with_running_task_is_not_stable(self):
        data = response("was:5")
        data["services"][0]["desiredCount"] = 0
        with self.assertRaisesRegex(SystemExit, "not stable"):
            check_service(data, "was:5")

    def test_missing_rollout_state_is_not_stable(self):
        data = response("was:5")
        del data["services"][0]["deployments"][0]["rolloutState"]
        with self.assertRaisesRegex(SystemExit, "not stable"):
            check_service(data, "was:5")

    @patch("verify.check_health")
    @patch("verify.time.sleep")
    @patch("verify.subprocess.check_output")
    def test_waits_for_rollout(self, aws, sleep, health):
        running = response("was:5")
        running["services"][0]["deployments"][0]["rolloutState"] = "IN_PROGRESS"
        old = response("was:5")
        old["services"][0]["deployments"].append({"status": "ACTIVE", "rolloutState": "COMPLETED"})
        aws.side_effect = [json.dumps(running), json.dumps(old), json.dumps(response("was:5"))]
        verify(self.CONFIG)
        self.assertEqual(aws.call_count, 3)
        health.assert_called_once()

    @patch("verify.check_health")
    @patch("verify.time.sleep")
    @patch("verify.subprocess.check_output")
    def test_gives_up_when_rollout_never_completes(self, aws, sleep, health):
        running = response("was:5")
        running["services"][0]["deployments"][0]["rolloutState"] = "IN_PROGRESS"
        aws.return_value = json.dumps(running)
        with self.assertRaisesRegex(SystemExit, "not stable"):
            verify(self.CONFIG)
        self.assertEqual(aws.call_count, 60)
        self.assertEqual(sleep.call_count, 59)
        health.assert_not_called()

    @patch("verify.time.sleep")
    @patch("verify.subprocess.check_output")
    def test_failed_rollout_is_not_retried(self, aws, sleep):
        failed = response("was:5")
        failed["services"][0]["deployments"][0]["rolloutState"] = "FAILED"
        aws.return_value = json.dumps(failed)
        with self.assertRaisesRegex(SystemExit, "not stable"):
            verify(self.CONFIG)
        aws.assert_called_once()
        sleep.assert_not_called()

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
