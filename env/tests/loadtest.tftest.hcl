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
      aws_security_group.host.vpc_id == var.vpc_id &&
      one(aws_instance.host.metadata_options).http_tokens == "required" &&
      one(aws_instance.host.root_block_device).encrypted &&
      aws_instance.host.iam_instance_profile == "aiops-host-loadtest" &&
      toset(keys(aws_vpc_security_group_egress_rule.web)) == toset(["80", "443"])
    )
    error_message = "The EC2 host must use the supplied subnet, web egress, encrypted EBS, IMDSv2 and a dedicated role."
  }
  assert {
    condition = (
      alltrue([for action in jsondecode(aws_iam_role_policy.session.policy).Statement[0].Action :
        startswith(action, "ssmmessages:") || action == "ssm:UpdateInstanceInformation"
      ]) &&
      strcontains(aws_instance.host.user_data, "sha256sum --check") &&
      strcontains(aws_instance.host.user_data, "k6 inspect") &&
      strcontains(aws_instance.host.user_data, "/healthz") &&
      length(aws_iam_role_policy.bundle) == 0 && !strcontains(aws_instance.host.user_data, "aiops-k6-sync") &&
      !strcontains(aws_instance.host.user_data, "k6 run") &&
      !strcontains(aws_instance.host.user_data, "\r") &&
      aws_instance.host.user_data_replace_on_change
    )
    error_message = "Allow only session permissions. Verify the k6 binary and inspect the script without starting traffic."
  }
}

run "private_k6_bundle" {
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
    bundle    = { bucket = "aiops-test-k6", owner = "123456789012" }
  }
  assert {
    condition = (
      one(jsondecode(aws_iam_role_policy.bundle[0].policy).Statement).Action == "s3:GetObject" &&
      one(jsondecode(aws_iam_role_policy.bundle[0].policy).Statement).Resource == "arn:aws:s3:::aiops-test-k6/k6/current.tar.gz" &&
      strcontains(aws_instance.host.user_data, "sync_bundle.py aiops-test-k6 123456789012 ap-northeast-2") &&
      strcontains(aws_instance.host.user_data, "systemctl enable --now aiops-k6-sync.timer") &&
      !strcontains(aws_instance.host.user_data, "k6 run") &&
      length(base64encode(aws_instance.host.user_data)) <= 21844
    )
    error_message = "Sync the private bundle without starting tests or exceeding the EC2 user-data limit."
  }
}
