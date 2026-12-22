import json
import subprocess
import sys
import unittest
from pathlib import Path

import credentials

SCRIPT = Path(__file__).with_name("credentials.py")
SECRET = {"DB_USERNAME": "tripapp", "DB_PASSWORD": 'p@ss w"ord=1'}


def parse(env_file):
    return dict(line.split("=", 1) for line in env_file.splitlines())


class CredentialsTests(unittest.TestCase):
    def test_postgres_uses_app_account_and_random_internal_passwords(self):
        env = parse(credentials.render("postgres", "tripadvisor", "", SECRET))
        self.assertEqual(env["PG_ROLE"], "primary")
        self.assertEqual(env["POSTGRES_DB"], "tripadvisor")
        self.assertEqual((env["APP_DB_USER"], env["APP_DB_PASSWORD"]), ("tripapp", SECRET["DB_PASSWORD"]))
        for key in ["POSTGRES_PASSWORD", "REPLICATION_PASSWORD", "MONITOR_DB_PASSWORD"]:
            self.assertRegex(env[key], "^[0-9a-f]{48}$")
        self.assertNotEqual(env["POSTGRES_PASSWORD"], parse(credentials.render("postgres", "tripadvisor", "", SECRET))["POSTGRES_PASSWORD"])

    def test_pgbouncer_points_at_postgres_with_app_account(self):
        env = parse(credentials.render("pgbouncer", "tripadvisor", "10.42.32.10", SECRET))
        self.assertEqual(env["PGBOUNCER_DB_HOST"], "10.42.32.10")
        self.assertEqual(env["PGBOUNCER_DB_NAME"], "tripadvisor")
        self.assertEqual((env["PGBOUNCER_DB_USER"], env["PGBOUNCER_DB_PASSWORD"]), ("tripapp", SECRET["DB_PASSWORD"]))
        self.assertEqual(env["PGBOUNCER_STATS_USER"], "pgstats")
        self.assertRegex(env["PGBOUNCER_STATS_PASSWORD"], "^[0-9a-f]{48}$")

    def test_rejects_unusable_secrets(self):
        for secret in [
            {"DB_USERNAME": name, "DB_PASSWORD": "x"} for name in ["postgres", "replicator", "pgmonitor", "pgstats"]
        ] + [
            {"DB_USERNAME": "tripapp", "DB_PASSWORD": "a\nb"},
            {"DB_USERNAME": "trip\rapp", "DB_PASSWORD": "x"},
            {"DB_USERNAME": "tripapp"},
            {"DB_USERNAME": "", "DB_PASSWORD": "x"},
            {"DB_USERNAME": "tripapp", "DB_PASSWORD": 1},
            ["tripapp", "x"],
            "tripapp",
        ]:
            with self.subTest(secret=secret), self.assertRaises(ValueError):
                credentials.render("postgres", "tripadvisor", "", secret)

    def test_cli_reports_one_line_without_secret_values(self):
        for stdin in ['["s3cr3t-value"]', "not json s3cr3t-value", '{"DB_USERNAME": "postgres", "DB_PASSWORD": "s3cr3t-value"}']:
            with self.subTest(stdin=stdin):
                result = subprocess.run(
                    [sys.executable, "-I", str(SCRIPT), "postgres", "tripadvisor", ""],
                    input=stdin, capture_output=True, text=True, check=False,
                )
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, "")
                self.assertEqual(len(result.stderr.splitlines()), 1)
                self.assertNotIn("s3cr3t-value", result.stderr)

    def test_cli_writes_env_file(self):
        result = subprocess.run(
            [sys.executable, "-I", str(SCRIPT), "pgbouncer", "tripadvisor", "10.42.32.10"],
            input=json.dumps(SECRET), capture_output=True, text=True, check=True,
        )
        self.assertEqual(parse(result.stdout)["PGBOUNCER_DB_USER"], "tripapp")


if __name__ == "__main__":
    unittest.main()
