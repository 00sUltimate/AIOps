mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_ami" {
    defaults = { id = "ami-0123456789abcdef0", root_device_name = "/dev/sda1" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

run "disabled_by_default" {
  command = plan
  variables {
    aws_account_id                = "123456789012"
    network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
    storage_images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    app_image_tag                = null
    was_release                  = null
    existing_ecr_repository_name = null
    observability_enabled        = false
  }
  assert {
    condition     = length(module.mongodb_ha) == 0 && output.mongodb_ha == null && output.storage.postgres_endpoint.port == 5432
    error_message = "MongoDB must remain opt-in alongside the current storage stack."
  }
}

run "enabled_in_env" {
  command = plan
  variables {
    aws_account_id                = "123456789012"
    network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
    app_image_tag                 = null
    was_release                   = null
    existing_ecr_repository_name  = null
    observability_enabled         = false
    mongodb_ha = {
      ami_id     = "ami-0123456789abcdef0"
      secret_arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:mongodb-abcdef"
    }
  }
  assert {
    condition     = length(module.mongodb_ha) == 1 && length(output.mongodb_ha.members) == 3 && output.mongodb_ha.port == 27017
    error_message = "Enable exactly one standalone MongoDB group without a monitoring dependency."
  }
}

variables {
  name                  = "aiops"
  region                = "ap-northeast-2"
  vpc_id                = "vpc-0123456789abcdef0"
  data_subnet_id        = "subnet-00000000000000001"
  data_az               = "ap-northeast-2a"
  app_security_group_id = "sg-00000000000000001"
  monitoring_enabled    = true
  monitoring_sg_id      = "sg-00000000000000002"
  config = {
    ami_id     = "ami-0123456789abcdef0"
    secret_arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:mongodb-abcdef"
  }
}

run "single_az" {
  # Data volumes are protected from destruction, including mock apply teardown.
  command = plan
  module {
    source = "../modules/mongodb_ha"
  }
  assert {
    condition = (
      aws_autoscaling_group.mongodb.min_size == 3 && aws_autoscaling_group.mongodb.max_size == 3 &&
      aws_autoscaling_group.mongodb.desired_capacity == 3 &&
      aws_autoscaling_group.mongodb.health_check_type == "EC2" &&
      one(aws_autoscaling_group.mongodb.vpc_zone_identifier) == var.data_subnet_id &&
      length(aws_network_interface.slot) == 3 &&
      alltrue([for eni in aws_network_interface.slot : eni.subnet_id == var.data_subnet_id]) &&
      alltrue([for ep in aws_vpc_endpoint.api : one(ep.subnet_ids) == var.data_subnet_id]) &&
      length(aws_ebs_volume.data) == 3 && length(output.cluster.volume_ids) == 3 &&
      alltrue([for i, disk in aws_ebs_volume.data :
        disk.availability_zone == var.data_az && disk.encrypted && disk.size == 20 &&
        disk.type == "gp3" && disk.tags.Name == aws_network_interface.slot[i].tags.Name
      ]) &&
      one(aws_launch_template.mongodb.block_device_mappings).device_name == "/dev/sda1" &&
      one(aws_launch_template.mongodb.network_interfaces).associate_public_ip_address == "false" &&
      one(aws_launch_template.mongodb.metadata_options).http_tokens == "required"
    )
    error_message = "Place all nodes and private interfaces in one subnet, with IMDSv2 and valid user data."
  }
  assert {
    condition = (
      output.cluster.replica_set == "rs0" && length(output.cluster.members) == 3 &&
      alltrue([for i, seed in output.cluster.members : seed == "node-${i + 1}.aiops-mongodb.internal:27017"]) &&
      output.cluster.port == 27017 && length(output.cluster.mongodb_exporters) == 3 &&
      length(aws_route53_record.node) == 3 &&
      alltrue([for i, r in aws_route53_record.node : r.type == "A" && r.name == local.nodes[i].host]) &&
      local.settings.secret == var.config.secret_arn
    )
    error_message = "Keep private DNS mapped to persistent ENIs and scope secrets to one ARN."
  }
  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.flow) == 5 &&
      aws_vpc_security_group_ingress_rule.flow["data"].referenced_security_group_id == var.app_security_group_id &&
      aws_vpc_security_group_egress_rule.flow["data"].from_port == 27017 &&
      aws_vpc_security_group_ingress_rule.flow["replication"].from_port == 27017 &&
      aws_vpc_security_group_egress_rule.flow["replication"].to_port == 27017 &&
      aws_vpc_security_group_ingress_rule.flow["node_exporter"].from_port == 9100 &&
      aws_vpc_security_group_ingress_rule.flow["mongodb_exporter"].referenced_security_group_id == var.monitoring_sg_id &&
      aws_vpc_security_group_egress_rule.flow["mongodb_exporter"].to_port == 9216
    )
    error_message = "Restrict data, discovery and scrape traffic to the expected peers."
  }
}

run "no_monitoring" {
  command = plan
  module {
    source = "../modules/mongodb_ha"
  }
  variables {
    monitoring_enabled = false
    monitoring_sg_id   = null
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.flow) == 3 && length(aws_vpc_security_group_egress_rule.flow) == 3
    error_message = "No exporter rules when monitoring is disabled."
  }
}

run "reject_unreachable_secret" {
  command = plan
  module {
    source = "../modules/mongodb_ha"
  }
  variables {
    region = "ap-northeast-1"
  }
  expect_failures = [aws_launch_template.mongodb]
}
