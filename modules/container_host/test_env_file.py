import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import env_file

SCRIPT = Path(__file__).with_name("env_file.py")
CONFIG = {"environment": {"REDIS_MAXMEMORY": "256mb"}, "secret_env": {"REDIS_PASSWORD": "REDIS_PASSWORD"}}


class EnvFileTests(unittest.TestCase):
    def test_merges_plain_settings_and_named_secret_keys(self):
        secret = {"REDIS_PASSWORD": 'p@ss w"ord=1', "OTHER": "unused"}
        self.assertEqual(
            env_file.render(CONFIG, secret),
            'REDIS_MAXMEMORY=256mb\nREDIS_PASSWORD=p@ss w"ord=1\n',
        )

    def test_rejects_unusable_input(self):
        cases = [
            (CONFIG, ["not", "an", "object"]),
            (CONFIG, {}),
            (CONFIG, {"REDIS_PASSWORD": ""}),
            (CONFIG, {"REDIS_PASSWORD": 1}),
            (CONFIG, {"REDIS_PASSWORD": "a\nb"}),
            ({"environment": {"A": "x\r"}, "secret_env": {}}, {}),
            ({"environment": {"REDIS_PASSWORD": "x"}, "secret_env": {"REDIS_PASSWORD": "REDIS_PASSWORD"}}, {"REDIS_PASSWORD": "y"}),
        ]
        for config, secret in cases:
            with self.subTest(config=config, secret=secret), self.assertRaises(ValueError):
                env_file.render(config, secret)

    def test_cli_exits_without_printing_the_secret(self):
        with tempfile.NamedTemporaryFile("w", suffix=".json") as config:
            json.dump(CONFIG, config)
            config.flush()
            run = subprocess.run(
                [sys.executable, "-B", str(SCRIPT), config.name],
                input=json.dumps({"REDIS_PASSWORD": "top\nsecret"}),
                capture_output=True,
                text=True,
            )
        self.assertNotEqual(run.returncode, 0)
        self.assertEqual(run.stdout, "")
        self.assertNotIn("top", run.stderr)


if __name__ == "__main__":
    unittest.main()
