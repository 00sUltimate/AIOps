import unittest
from unittest.mock import Mock, patch

from modules.postgres_ha import proxy


class ProxyTests(unittest.TestCase):
    def test_discovery_filters_group_and_uses_all_pages(self):
        api = Mock()
        pager = api.get_paginator.return_value
        pager.paginate.return_value = [
            {"Reservations": [{"Instances": [{"PrivateIpAddress": ip}]}]}
            for ip in ("10.42.32.7", "10.42.33.8")
        ]
        hosts = proxy.discover(api, {"db_asg": "test-pg", "db_sg": "sg-db"})
        self.assertEqual(hosts, {"10.42.32.7", "10.42.33.8"})
        filters = {item["Name"]: item["Values"] for item in pager.paginate.call_args.kwargs["Filters"]}
        self.assertEqual(filters, {
            "tag:aws:autoscaling:groupName": ["test-pg"],
            "instance.group-id": ["sg-db"],
            "instance-state-name": ["running"],
        })

    @patch.object(proxy, "command")
    def test_only_replace_departed_member_and_require_fresh_primary_check(self, cli):
        stats = (
            "# pxname,svname,type,status,addr\n"
            "pool,pgbouncer,2,UP,127.0.0.1:6432\n"
            "postgres,pg1,2,UP,10.42.32.7:5432\n"
            "postgres,pg2,2,DOWN,10.42.33.8:5432\n"
            "postgres,pg3,2,MAINT,127.0.0.1:5432\n"
        )
        cli.side_effect = lambda line: stats if line == "show stat" else ""
        proxy.reconcile({"10.42.32.7", "10.42.33.9"})
        self.assertEqual([call.args[0] for call in cli.call_args_list], [
            "show stat",
            "set server postgres/pg2 state maint",
            "shutdown sessions server postgres/pg2",
            "set server postgres/pg2 addr 10.42.33.9",
            "set server postgres/pg2 state drain",
            "set server postgres/pg2 health down",
            "set server postgres/pg2 state ready",
        ])

    @patch.object(proxy, "command")
    def test_address_failure_does_not_enable_slot(self, cli):
        cli.side_effect = [
            "# pxname,svname,type,status,addr\npostgres,pg1,2,MAINT,127.0.0.1:5432",
            "Invalid address",
        ]
        with self.assertRaises(RuntimeError):
            proxy.reconcile({"10.42.32.7"})
        self.assertEqual(cli.call_count, 2)
