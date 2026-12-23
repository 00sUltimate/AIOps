mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

variables {
  aws_account_id                = "123456789012"
  network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
  app_image_tag                 = null
  was_release                   = null
  existing_ecr_repository_name  = null
}

run "disabled_by_default" {
  command = plan
  assert {
    condition     = length(module.loadtest) == 0 && output.loadtest == null
    error_message = "By default no load generator should be created."
  }
}

run "enable_one_bastion" {
  command = plan
  variables {
    loadtest_enabled = true
  }
  assert {
    condition     = length(module.loadtest) == 1
    error_message = "Enabling load testing must plan exactly one host module."
  }
}

run "public_k6_host" {
  command = plan
  module {
    source = "../modules/loadtest"
  }
  variables {
    name      = "aiops"
    region    = "ap-northeast-2"
    vpc_id    = "vpc-0123456789abcdef0"
    subnet_id = "subnet-0123456789abcdef0"
    tags      = {}
  }
  assert {
    condition = (
      aws_instance.host.subnet_id == var.subnet_id && aws_instance.host.associate_public_ip_address &&
      aws_security_group.host.vpc_id == var.vpc_id && length(aws_vpc_security_group_ingress_rule.ssh) == 0 &&
      output.connection.ssh_target == null && !strcontains(aws_instance.host.user_data, "phase=ssh") &&
      one(aws_instance.host.metadata_options).http_tokens == "required" &&
      one(aws_instance.host.root_block_device).encrypted &&
      aws_instance.host.iam_instance_profile == "aiops-host-loadtest" &&
      toset(keys(aws_vpc_security_group_egress_rule.web)) == toset(["80", "443"])
    )
    error_message = "The public EC2 host must have no inbound rules and use web egress, encrypted EBS, IMDSv2 and a dedicated role."
  }
  assert {
    condition = (
      output.connection.region == var.region && output.connection.subnet_id == var.subnet_id &&
      output.connection.instance_name == aws_instance.host.tags.Name &&
      toset(keys(output.connection)) == toset([
        "instance_id", "instance_name", "region", "public_ip", "private_ip", "subnet_id", "security_group_id", "ssh_target", "session_url"
      ])
    )
    error_message = "Expose the Session Manager target and EC2 network details for troubleshooting."
  }
  assert {
    condition = (
      toset(one(jsondecode(aws_iam_role_policy.session.policy).Statement).Action) == toset([
        "ssm:UpdateInstanceInformation", "ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel",
        "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel"
      ]) &&
      strcontains(aws_instance.host.user_data, "sha256sum --check") &&
      strcontains(aws_instance.host.user_data, "k6 inspect") &&
      strcontains(aws_instance.host.user_data, "/healthz") &&
      !strcontains(aws_instance.host.user_data, "k6 run") &&
      !strcontains(aws_instance.host.user_data, "\r") &&
      aws_instance.host.user_data_replace_on_change
    )
    error_message = "Allow only session permissions. Verify the k6 binary and inspect the script without starting traffic."
  }
}

run "single_ssh_client" {
  command = plan
  module {
    source = "../modules/loadtest"
  }
  variables {
    name      = "aiops"
    region    = "ap-northeast-2"
    vpc_id    = "vpc-0123456789abcdef0"
    subnet_id = "subnet-0123456789abcdef0"
    tags      = {}
    ssh       = { key_name = "example-bastion-key", source_cidr = "203.0.113.10/32" }
  }
  assert {
    condition = (
      aws_instance.host.key_name == var.ssh.key_name &&
      strcontains(aws_instance.host.user_data, "systemctl is-active --quiet sshd") &&
      length(aws_vpc_security_group_ingress_rule.ssh) == 1 &&
      one(aws_vpc_security_group_ingress_rule.ssh).cidr_ipv4 == var.ssh.source_cidr &&
      one(aws_vpc_security_group_ingress_rule.ssh).ip_protocol == "tcp" &&
      one(aws_vpc_security_group_ingress_rule.ssh).from_port == 22 &&
      one(aws_vpc_security_group_ingress_rule.ssh).to_port == 22
    )
    error_message = "Direct SSH must use the existing key and allow only TCP 22 from the requested IPv4 address."
  }
}

run "reject_public_ssh" {
  command = plan
  module {
    source = "../modules/loadtest"
  }
  variables {
    name      = "aiops"
    region    = "ap-northeast-2"
    vpc_id    = "vpc-0123456789abcdef0"
    subnet_id = "subnet-0123456789abcdef0"
    tags      = {}
    ssh       = { key_name = "example-bastion-key", source_cidr = "0.0.0.0/0" }
  }
  expect_failures = [var.ssh]
}

run "reject_empty_key" {
  command = plan
  module {
    source = "../modules/loadtest"
  }
  variables {
    name      = "aiops"
    region    = "ap-northeast-2"
    vpc_id    = "vpc-0123456789abcdef0"
    subnet_id = "subnet-0123456789abcdef0"
    tags      = {}
    ssh       = { key_name = "   ", source_cidr = "203.0.113.10/32" }
  }
  expect_failures = [var.ssh]
}
