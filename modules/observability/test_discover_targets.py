import contextlib
import io
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import discover_targets

VPC = "vpc-0123456789abcdef0"
WAS = ("aiops-was", "aiops-was")
FILES = ["cadvisor", "mongodb", "nginx", "node", "pgbouncer", "postgres", "redis", "was"]


def instance(role, targets, address="10.42.32.10", state="running"):
    tags = {"MetricsRole": role, "MetricsTargets": targets, "Name": f"aiops-{role}"}
    return {
        "InstanceId": f"i-{role}",
        "PrivateIpAddress": address,
        "State": {"Name": state},
        "Tags": [{"Key": key, "Value": value} for key, value in tags.items() if value is not None],
    }


def task(address):
    details = [{"name": "subnetId", "value": "subnet-1"}]
    if address:
        details.append({"name": "privateIPv4Address", "value": address})
    return {"attachments": [{"type": "ElasticNetworkInterface", "details": details}]}


class FakeAws:
    """Stands in for subprocess.run and answers the three AWS CLI commands."""

    def __init__(self, instances=(), tasks=(), fail=(), failures=()):
        self.instances, self.tasks, self.fail, self.failures = list(instances), list(tasks), fail, list(failures)
        self.calls = []

    def __call__(self, command, **options):
        self.calls.append(command)
        operation = command[2]
        if operation in self.fail:
            raise subprocess.CalledProcessError(254, command)
        if operation == "describe-instances":
            # 한 예약에 인스턴스가 여럿일 수도, 예약이 여럿일 수도 있다.
            body = {"Reservations": [{"Instances": self.instances[:2]}, {"Instances": self.instances[2:]}]}
        elif operation == "list-tasks":
            body = {"taskArns": [f"arn:task/{index}" for index in range(len(self.tasks))]}
        else:
            arns = command[command.index("--tasks") + 1:command.index("--output")]
            if len(arns) > 100:
                raise subprocess.CalledProcessError(254, command)
            body = {"tasks": [self.tasks[int(arn.split("/")[1])] for arn in arns], "failures": self.failures}
        return subprocess.CompletedProcess(command, 0, stdout=json.dumps(body))


class DiscoverTargetsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)

    def run_main(self, fake, was=WAS):
        self.stderr = io.StringIO()
        with mock.patch.object(discover_targets.subprocess, "run", fake), contextlib.redirect_stderr(self.stderr):
            return discover_targets.main(str(self.directory), VPC, *was)

    def read(self, name):
        return json.loads((self.directory / f"{name}.yml").read_text())

    def keep_old_files(self):
        for name in FILES:
            (self.directory / f"{name}.yml").write_text("old")

    def kept(self):
        return [name for name in FILES if (self.directory / f"{name}.yml").read_text() == "old"]

    def test_writes_every_file_with_the_labels_the_rules_expect(self):
        fake = FakeAws(
            [
                instance("postgres", "cadvisor:9101 node:9100 postgres:9187", "10.42.32.10"),
                instance("pgbouncer", "node:9100 pgbouncer:9127", "10.42.32.11"),
                instance("redis", "node:9100 redis:9121", "10.42.32.12"),
                instance("nginx", "nginx:9113 node:9100", "10.42.32.13"),
                instance("mongodb", "mongodb:9216 node:9100", "10.42.32.14"),
            ],
            [task("10.42.16.21"), task("10.42.16.20")],
        )
        self.assertEqual(self.run_main(fake), 0, self.stderr.getvalue())
        expected = {
            "cadvisor": [{"targets": ["10.42.32.10:9101"], "labels": {"target": "cadvisor:postgres", "role": "postgres"}}],
            "postgres": [{"targets": ["10.42.32.10:9187"], "labels": {"target": "postgres:main"}}],
            "pgbouncer": [{"targets": ["10.42.32.11:9127"], "labels": {"target": "pgbouncer:main"}}],
            "redis": [{"targets": ["10.42.32.12:9121"], "labels": {"target": "redis:main"}}],
            "nginx": [{"targets": ["10.42.32.13:9113"], "labels": {"target": "nginx:db-proxy"}}],
            "mongodb": [{"targets": ["10.42.32.14:9216"], "labels": {"target": "mongodb:main"}}],
            "node": [
                {"targets": [f"10.42.32.{host}:9100"], "labels": {"target": f"node:{role}", "role": role}}
                for host, role in [(10, "postgres"), (11, "pgbouncer"), (12, "redis"), (13, "nginx"), (14, "mongodb")]
            ],
            "was": [
                {"targets": ["10.42.16.20:8081"], "labels": {"target": "ecs:was-api"}},
                {"targets": ["10.42.16.21:8081"], "labels": {"target": "ecs:was-api"}},
            ],
        }
        self.assertEqual({name: self.read(name) for name in FILES}, expected)
        self.assertEqual(sorted(os.listdir(self.directory)), [f"{name}.yml" for name in FILES])

    def test_asks_only_for_this_deployment_and_includes_stopped_hosts(self):
        fake = FakeAws([instance("redis", "redis:9121", state="stopped")])
        self.assertEqual(self.run_main(fake), 0)
        self.assertEqual(fake.calls[0], [
            "aws", "ec2", "describe-instances", "--filters", f"Name=vpc-id,Values={VPC}", "Name=tag-key,Values=MetricsRole",
            "Name=instance-state-name,Values=running,stopping,stopped", "--output", "json",
        ])
        self.assertEqual(fake.calls[1], [
            "aws", "ecs", "list-tasks", "--cluster", "aiops-was", "--service-name", "aiops-was", "--desired-status", "RUNNING", "--output", "json",
        ])
        self.assertEqual(self.read("redis")[0]["targets"], ["10.42.32.10:9121"])

    def test_writes_empty_lists_without_targets(self):
        self.keep_old_files()
        self.assertEqual(self.run_main(FakeAws()), 0)
        self.assertEqual([(self.directory / f"{name}.yml").read_text() for name in FILES], ["[]"] * len(FILES))

    def test_without_a_was_service_ecs_is_not_called(self):
        self.keep_old_files()
        fake = FakeAws()
        self.assertEqual(self.run_main(fake, was=()), 0)
        self.assertEqual([call[1] for call in fake.calls], ["ec2"])
        self.assertEqual(self.read("was"), [])

    def test_skips_only_the_unusable_instance_and_reports_it(self):
        cases = [(targets, "10.42.32.10") for targets in [None, "", " ", "node", "node:", "node:x", "node:9100,redis:9121"]]
        for targets, address in [*cases, ("node:9100 redis:9121", None)]:
            with self.subTest(targets=targets, address=address):
                fake = FakeAws([instance("redis", targets, address), instance("nginx", "node:9100", "10.42.32.13")], [task("10.42.16.20")])
                self.assertEqual(self.run_main(fake), 1)
                self.assertIn("i-redis", self.stderr.getvalue())
                self.assertEqual([group["labels"]["role"] for group in self.read("node")], ["nginx"])
                self.assertEqual(self.read("redis"), [])
                self.assertEqual(len(self.read("was")), 1)

    def test_a_bad_entry_leaves_the_other_targets_of_the_host(self):
        for entry in ["other:1", "redis:x"]:
            with self.subTest(entry=entry):
                self.assertEqual(self.run_main(FakeAws([instance("redis", f"{entry} node:9100")])), 1)
                self.assertIn(f"i-redis: bad MetricsTargets entry '{entry}'", self.stderr.getvalue())
                self.assertEqual([group["targets"] for group in self.read("node")], [["10.42.32.10:9100"]])
                self.assertEqual(self.read("redis"), [])

    def test_ec2_failure_keeps_host_files_and_still_updates_the_was(self):
        self.keep_old_files()
        self.assertEqual(self.run_main(FakeAws(tasks=[task("10.42.16.20")], fail=["describe-instances"])), 1)
        self.assertEqual(self.kept(), [name for name in FILES if name != "was"])
        self.assertEqual(self.read("was")[0]["targets"], ["10.42.16.20:8081"])

    def test_ecs_failure_keeps_the_was_file_and_still_updates_hosts(self):
        cases = [
            {"fail": ["list-tasks"]},
            {"fail": ["describe-tasks"]},
            {"failures": [{"arn": "arn:task/0", "reason": "ACCESS_DENIED"}]},
        ]
        for case in cases:
            with self.subTest(case=case):
                self.keep_old_files()
                fake = FakeAws([instance("redis", "redis:9121")], [task("10.42.16.20")], **case)
                self.assertEqual(self.run_main(fake), 1)
                self.assertEqual(self.kept(), ["was"])
                self.assertEqual(self.read("redis")[0]["targets"], ["10.42.32.10:9121"])

    def test_a_hanging_or_garbled_cli_counts_as_a_failure(self):
        for result in [subprocess.TimeoutExpired("aws", 20), subprocess.CompletedProcess([], 0, stdout="")]:
            with self.subTest(result=result):
                self.keep_old_files()
                run = mock.Mock(side_effect=[result, result])
                self.assertEqual(self.run_main(run), 1)
                self.assertEqual(self.kept(), FILES)
                self.assertEqual([call.kwargs["timeout"] for call in run.call_args_list], [20, 20])

    def test_tasks_gone_or_without_an_address_are_not_errors(self):
        fake = FakeAws(tasks=[task(None), task("10.42.16.20")], failures=[{"arn": "arn:task/9", "reason": "MISSING"}])
        self.assertEqual(self.run_main(fake), 0, self.stderr.getvalue())
        self.assertEqual([group["targets"] for group in self.read("was")], [["10.42.16.20:8081"]])

    def test_describes_more_than_100_tasks_in_batches(self):
        fake = FakeAws(tasks=[task(f"10.42.{16 + index // 250}.{index % 250}") for index in range(201)])
        self.assertEqual(self.run_main(fake), 0, self.stderr.getvalue())
        self.assertEqual([call[2] for call in fake.calls].count("describe-tasks"), 3)
        self.assertEqual(len(self.read("was")), 201)

    def test_files_are_0644_and_replaced_from_the_same_directory(self):
        self.addCleanup(os.umask, os.umask(0o077))
        replaced = []

        def replace(source, target):
            self.assertNotEqual(source, target)
            replaced.append((os.path.dirname(source), os.stat(source).st_mode & 0o777))
            os.rename(source, target)

        with mock.patch.object(discover_targets.os, "replace", replace):
            self.assertEqual(self.run_main(FakeAws()), 0)
        self.assertEqual(replaced, [(str(self.directory), 0o644)] * len(FILES))
        self.assertEqual({path.stat().st_mode & 0o777 for path in self.directory.iterdir()}, {0o644})


if __name__ == "__main__":
    unittest.main()
