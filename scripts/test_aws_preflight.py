import io
import os
import subprocess
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

import aws_preflight as check


class PreflightTests(unittest.TestCase):
    @patch.dict(os.environ, {"PROJECT_ACCOUNT": "123456789012"})
    @patch("aws_preflight.query", return_value={"Account": "000000000000"})
    def test_account_mismatch_stops_before_inventory(self, query):
        with self.assertRaises(SystemExit):
            check.main()
        query.assert_called_once_with("sts", "get-caller-identity")

    @patch("aws_preflight.subprocess.run")
    def test_access_denied_is_unknown_and_errors_are_private(self, run):
        output = io.StringIO()
        with redirect_stdout(output):
            for error in ("(AccessDenied) private-identifier", "(404) private-identifier"):
                run.return_value = subprocess.CompletedProcess([], 1, "", error)
                check.show("State", check.query("s3api", "head-object"))
            run.side_effect = subprocess.TimeoutExpired("private-identifier", 45)
            check.show("State", check.query("s3api", "head-object"))
        self.assertEqual(output.getvalue(), "State: unknown\nState: no\nState: unknown\n")

    @patch.dict(os.environ, {"PROJECT_ACCOUNT": "123456789012"})
    @patch("aws_preflight.query")
    def test_metadata_only_and_no_identifiers_in_report(self, query):
        def metadata(service, operation, *args):
            if operation == "get-caller-identity":
                return {"Account": "123456789012"}
            if operation == "list-buckets":
                return {"Buckets": [{"Name": "aiops-private"}, {"Name": "unrelated"}]}
            if operation == "list-hosted-zones":
                return {"HostedZones": [{"Name": "jihodoo.shop.", "Config": {"PrivateZone": True}}]}
            return {"Arn": "sensitive-arn"}

        query.side_effect = metadata
        output = io.StringIO()
        with redirect_stdout(output):
            check.main()
        for value in ("123456789012", "aiops-private", "unrelated", "sensitive-arn"):
            self.assertNotIn(value, output.getvalue())
        self.assertIn("Public zone: no", output.getvalue())
        requests = [call.args for call in query.call_args_list]
        self.assertEqual([args[1] for args in requests if args[0] == "s3api"],
                         ["list-buckets", "head-object", "head-object"])
        self.assertEqual([args[1] for args in requests if args[0] == "secretsmanager"],
                         ["describe-secret"])
        for args in requests:
            self.assertNotIn("unrelated", args)
            self.assertTrue(args[1].startswith(("describe-", "list-", "get-", "head-")))
