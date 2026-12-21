mock_provider "aws" {
  mock_data "aws_ami" {
    defaults = { id = "ami-0123456789abcdef0", root_device_name = "/dev/sda1" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_lb" {
    defaults = {
      arn      = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/net/pg-ha/0123456789abcdef"
      dns_name = "writer.internal"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:targetgroup/pg-ha/0123456789abcdef" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/pg-ha" }
  }
  mock_resource "aws_vpc_endpoint" {
    defaults = { dns_entry = [{ dns_name = "secrets.internal", hosted_zone_id = "Z123" }] }
  }
}

run "disabled_with_legacy_storage" {
  command = plan
  variables {
    aws_account_id                = "123456789012"
    network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
    postgres_ha                   = null
    storage_ami_ids = {
      postgres  = "ami-00000000000000001"
      pgbouncer = "ami-00000000000000002"
    }
    app_image_tag                = null
    was_release                  = null
    existing_ecr_repository_name = null
    observability_enabled        = false
  }
  assert {
    condition = (
      length(module.postgres_ha) == 0 && output.postgres_ha == null &&
      output.storage.pgbouncer_endpoint.port == 6432 && output.storage.postgres_endpoint.port == 5432
    )
    error_message = "Existing deployments should not allocate PostgreSQL HA resources."
  }
}

variables {
  name                  = "aiops"
  region                = "ap-northeast-2"
  vpc_id                = "vpc-0123456789abcdef0"
  vpc_cidr              = "10.42.0.0/16"
  data_subnet_ids       = ["subnet-00000000000000001", "subnet-00000000000000002"]
  app_security_group_id = "sg-00000000000000001"
  config = {
    ami_id                 = "ami-0123456789abcdef0"
    etcd_hosts             = ["dcs1.internal", "dcs2.internal", "dcs3.internal"]
    etcd_security_group_id = "sg-00000000000000002"
    secret_arn             = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:pg-ha-abcdef"
  }
}

run "one_writer_three_peers" {
  module {
    source = "../modules/postgres_ha"
  }
  assert {
    condition = (
      aws_autoscaling_group.postgres.min_size == 3 &&
      aws_autoscaling_group.postgres.desired_capacity == 3 &&
      aws_autoscaling_group.postgres.max_size == 3 &&
      aws_autoscaling_group.postgres.health_check_type == "EC2" &&
      aws_autoscaling_group.postgres.vpc_zone_identifier == toset(var.data_subnet_ids) &&
      one(aws_autoscaling_group.postgres.target_group_arns) == aws_lb_target_group.writer.arn &&
      one(aws_autoscaling_group.postgres.launch_template).id == aws_launch_template.postgres.id
    )
    error_message = "One fixed three-node ASG must keep both standbys even when the writer check returns 503."
  }

  assert {
    condition = (
      aws_lb.writer.internal && aws_lb.writer.enable_cross_zone_load_balancing &&
      aws_lb.writer.load_balancer_type == "network" &&
      one(aws_lb_listener.writer.default_action).target_group_arn == aws_lb_target_group.writer.arn &&
      aws_lb_target_group.writer.port == 6432 && output.cluster.pgbouncer_endpoint.port == 6432 &&
      output.cluster.pgbouncer_endpoint.host == aws_lb.writer.dns_name &&
      one(aws_lb_target_group.writer.health_check).port == "8008" &&
      one(aws_lb_target_group.writer.health_check).path == "/primary" &&
      one(aws_lb_target_group.writer.health_check).matcher == "200"
    )
    error_message = "The private writer must expose PgBouncer and only target the Patroni primary."
  }

  assert {
    condition = (
      !one(aws_launch_template.postgres.network_interfaces).associate_public_ip_address &&
      one(aws_launch_template.postgres.metadata_options).http_tokens == "required" &&
      one(aws_launch_template.postgres.block_device_mappings).device_name == "/dev/sda1" &&
      tobool(one(one(aws_launch_template.postgres.block_device_mappings).ebs).encrypted) &&
      !tobool(one(one(aws_launch_template.postgres.block_device_mappings).ebs).delete_on_termination) &&
      aws_vpc_security_group_egress_rule.ha["app_writer"].security_group_id == var.app_security_group_id &&
      aws_vpc_security_group_egress_rule.ha["app_writer"].to_port == 6432 &&
      aws_vpc_security_group_ingress_rule.ha["replication"].referenced_security_group_id == aws_security_group.ha["db"].id &&
      aws_vpc_security_group_ingress_rule.ha["replication"].from_port == 5432 &&
      aws_vpc_security_group_ingress_rule.ha["etcd"].security_group_id == var.config.etcd_security_group_id &&
      jsondecode(aws_iam_role_policy.secret.policy).Statement[0].Resource == var.config.secret_arn
    )
    error_message = "Enforce private clients, node-only replication, persistent encrypted disks, and one secret."
  }

  assert {
    condition = (
      length(base64decode(aws_launch_template.postgres.user_data)) < 16384 &&
      !strcontains(base64decode(aws_launch_template.postgres.user_data), "\r") &&
      strcontains(base64decode(aws_launch_template.postgres.user_data), "dcs3.internal:2379") &&
      strcontains(base64decode(aws_launch_template.postgres.user_data), "http://127.0.0.1:8008/primary")
    )
    error_message = "Render Linux startup scripts with the DCS hosts and local writer guard."
  }
}

run "reject_duplicate_dcs_members" {
  command = plan
  module {
    source = "../modules/postgres_ha"
  }
  variables {
    config = {
      ami_id                 = "ami-0123456789abcdef0"
      etcd_hosts             = ["dcs1.internal", "dcs1.internal", "dcs1.internal"]
      etcd_security_group_id = "sg-00000000000000002"
      secret_arn             = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:pg-ha-abcdef"
    }
  }
  expect_failures = [var.config]
}
