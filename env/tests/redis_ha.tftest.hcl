mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_ami" {
    defaults = { id = "ami-0123456789abcdef0", root_device_name = "/dev/sda1" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_vpc_endpoint" {
    defaults = { dns_entry = [{ dns_name = "redis.internal", hosted_zone_id = "Z123" }], prefix_list_id = "pl-12345678" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/redis" }
  }
  mock_resource "aws_dynamodb_table" {
    defaults = { arn = "arn:aws:dynamodb:ap-northeast-2:123456789012:table/aiops-redis-bootstrap" }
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
    condition     = length(module.redis_ha) == 0 && output.redis_ha == null && output.storage.postgres_endpoint.port == 5432
    error_message = "Redis must remain opt-in alongside the current storage stack."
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
    redis_ha = {
      ami_id     = "ami-0123456789abcdef0"
      secret_arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:redis-abcdef"
    }
  }
  assert {
    condition     = length(module.redis_ha) == 1 && length(output.redis_ha.sentinel_nodes) == 3 && output.redis_ha.redis_port == 6379
    error_message = "Enable exactly one standalone Redis group without a monitoring dependency."
  }
}

variables {
  name                  = "aiops"
  region                = "ap-northeast-2"
  vpc_id                = "vpc-0123456789abcdef0"
  data_subnet_id        = "subnet-00000000000000001"
  data_route_table_id   = "rtb-00000000000000001"
  app_security_group_id = "sg-00000000000000001"
  monitoring_enabled    = true
  monitoring_sg_id      = "sg-00000000000000002"
  config = {
    ami_id     = "ami-0123456789abcdef0"
    secret_arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:redis-abcdef"
  }
}

run "single_az" {
  module {
    source = "../modules/redis_ha"
  }
  assert {
    condition = (
      aws_autoscaling_group.redis.min_size == 3 && aws_autoscaling_group.redis.max_size == 3 &&
      aws_autoscaling_group.redis.desired_capacity == 3 &&
      aws_autoscaling_group.redis.health_check_type == "EC2" &&
      one(aws_autoscaling_group.redis.vpc_zone_identifier) == var.data_subnet_id &&
      length(aws_network_interface.slot) == 3 &&
      alltrue([for eni in aws_network_interface.slot : eni.subnet_id == var.data_subnet_id]) &&
      alltrue([for ep in aws_vpc_endpoint.api : one(ep.subnet_ids) == var.data_subnet_id]) &&
      one(aws_vpc_endpoint.dynamodb.route_table_ids) == var.data_route_table_id &&
      one(aws_launch_template.redis.network_interfaces).associate_public_ip_address == "false" &&
      one(aws_launch_template.redis.metadata_options).http_tokens == "required" &&
      length(aws_launch_template.redis.user_data) < 21844
    )
    error_message = "Place all nodes and private interfaces in one subnet, with IMDSv2 and valid user data."
  }
  assert {
    condition = (
      output.cluster.group == "aiops-redis" && length(output.cluster.sentinel_nodes) == 3 &&
      alltrue([for seed in output.cluster.sentinel_nodes : endswith(seed, ":26379")]) &&
      output.cluster.redis_port == 6379 && length(output.cluster.redis_exporters) == 3 &&
      length(aws_route53_record.node) == 3 &&
      alltrue([for i, r in aws_route53_record.node : one(r.records) == aws_network_interface.slot[i].private_ip]) &&
      jsondecode(aws_iam_role_policy.redis.policy).Statement[0].Resource == var.config.secret_arn
    )
    error_message = "Keep private DNS mapped to persistent ENIs and scope secrets to one ARN."
  }
  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.flow) == 7 &&
      aws_vpc_security_group_ingress_rule.flow["data"].referenced_security_group_id == var.app_security_group_id &&
      aws_vpc_security_group_egress_rule.flow["discover"].from_port == 26379 &&
      aws_vpc_security_group_ingress_rule.flow["replication"].from_port == 6379 &&
      aws_vpc_security_group_ingress_rule.flow["election"].referenced_security_group_id == aws_security_group.redis.id &&
      aws_vpc_security_group_ingress_rule.flow["node_exporter"].from_port == 9100 &&
      aws_vpc_security_group_ingress_rule.flow["redis_exporter"].referenced_security_group_id == var.monitoring_sg_id &&
      aws_vpc_security_group_egress_rule.flow["redis_exporter"].to_port == 9121
    )
    error_message = "Restrict data, discovery and scrape traffic to the expected peers."
  }
}

run "no_monitoring" {
  command = plan
  module {
    source = "../modules/redis_ha"
  }
  variables {
    monitoring_enabled = false
    monitoring_sg_id   = null
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.flow) == 5 && length(aws_vpc_security_group_egress_rule.flow) == 5
    error_message = "No exporter rules when monitoring is disabled."
  }
}
