import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import credentials

SCRIPT = Path(__file__).with_name("credentials.py")
SECRET = {"DB_USERNAME": "tripapp", "DB_PASSWORD": 'p@ss w"ord=1'}
DATA_SECRET = {"PG_REPLICATION_PASSWORD": 'repl "p=1', "PG_MONITOR_PASSWORD": "mon p'2"}


def parse(env_file):
    return dict(line.split("=", 1) for line in env_file.splitlines())


class CredentialsTests(unittest.TestCase):
    def test_postgres_uses_app_account_and_fixed_internal_passwords(self):
        env = parse(credentials.render("postgres", "tripadvisor", "", SECRET, DATA_SECRET))
        self.assertEqual(env["PG_ROLE"], "primary")
        self.assertEqual(env["POSTGRES_DB"], "tripadvisor")
        self.assertEqual((env["APP_DB_USER"], env["APP_DB_PASSWORD"]), ("tripapp", SECRET["DB_PASSWORD"]))
        self.assertEqual((env["REPLICATION_USER"], env["REPLICATION_PASSWORD"]), ("replicator", DATA_SECRET["PG_REPLICATION_PASSWORD"]))
        self.assertEqual((env["MONITOR_DB_USER"], env["MONITOR_DB_PASSWORD"]), ("pgmonitor", DATA_SECRET["PG_MONITOR_PASSWORD"]))
        self.assertRegex(env["POSTGRES_PASSWORD"], "^[0-9a-f]{48}$")
        self.assertNotEqual(env["POSTGRES_PASSWORD"], parse(credentials.render("postgres", "tripadvisor", "", SECRET, DATA_SECRET))["POSTGRES_PASSWORD"])

    def test_postgres_rejects_missing_or_unusable_data_secret_keys(self):
        for key in DATA_SECRET:
            for value in [None, "", 1, "a\nb", "a\rb", "a\0b"]:
                with self.subTest(key=key, value=value), self.assertRaisesRegex(ValueError, key):
                    credentials.render("postgres", "tripadvisor", "", SECRET, {**DATA_SECRET, key: value})
        for data_secret in [None, {}, ["x"]]:
            with self.subTest(data_secret=data_secret), self.assertRaises(ValueError):
                credentials.render("postgres", "tripadvisor", "", SECRET, data_secret)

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
                credentials.render("postgres", "tripadvisor", "", secret, DATA_SECRET)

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

    def test_cli_reads_data_secret_file(self):
        for data, expected in [(json.dumps(DATA_SECRET), 0), ("", 1), ('{"PG_REPLICATION_PASSWORD": "s3cr3t-value"}', 1)]:
            with self.subTest(data=data), tempfile.NamedTemporaryFile("w") as data_file:
                data_file.write(data)
                data_file.flush()
                result = subprocess.run(
                    [sys.executable, "-I", str(SCRIPT), "postgres", "tripadvisor", "", data_file.name],
                    input=json.dumps(SECRET), capture_output=True, text=True, check=False,
                )
                self.assertEqual(result.returncode, expected)
                self.assertNotIn("s3cr3t-value", result.stderr)
                if expected:
                    self.assertEqual((result.stdout, len(result.stderr.splitlines())), ("", 1))
                else:
                    self.assertEqual(parse(result.stdout)["MONITOR_DB_PASSWORD"], DATA_SECRET["PG_MONITOR_PASSWORD"])


if __name__ == "__main__":
    unittest.main()
