locals {
  group = "${var.name}-redis"
  nodes = [for eni in aws_network_interface.slot : { id = eni.id, ip = eni.private_ip }]
  settings = {
    group     = local.group
    nodes     = local.nodes
    region    = var.region
    table     = aws_dynamodb_table.bootstrap.name
    secret    = var.config.secret_arn
    endpoints = { for name, ep in aws_vpc_endpoint.api : name => "https://${ep.dns_entry[0].dns_name}" }
  }
}

data "aws_ami" "redis" {
  owners = ["self"]
  filter {
    name   = "image-id"
    values = [var.config.ami_id]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }
}

# Conditional creation records the single allowed empty-primary start.
resource "aws_dynamodb_table" "bootstrap" {
  name         = "${local.group}-bootstrap"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "cluster"
  attribute {
    name = "cluster"
    type = "S"
  }
}

resource "aws_launch_template" "redis" {
  name_prefix   = "${local.group}-"
  image_id      = data.aws_ami.redis.id
  instance_type = "t3.micro"
  user_data = base64gzip(replace(templatefile("${path.module}/bootstrap.sh.tftpl", {
    settings = jsonencode(local.settings)
    runtime  = file("${path.module}/runtime.py")
  }), "\r\n", "\n"))

  iam_instance_profile {
    name = aws_iam_instance_profile.redis.name
  }
  network_interfaces {
    device_index                = 0
    associate_public_ip_address = false
    security_groups             = [aws_security_group.redis.id]
  }
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  block_device_mappings {
    device_name = data.aws_ami.redis.root_device_name
    ebs {
      encrypted             = true
      volume_type           = "gp3"
      delete_on_termination = true
    }
  }
  tag_specifications {
    resource_type = "instance"
    tags          = { Name = local.group, RedisGroup = local.group }
  }
}

resource "aws_autoscaling_group" "redis" {
  name                = local.group
  min_size            = 3
  max_size            = 3
  desired_capacity    = 3
  vpc_zone_identifier = [var.data_subnet_id]
  health_check_type   = "EC2"
  enabled_metrics     = ["GroupInServiceInstances"]
  launch_template {
    id      = aws_launch_template.redis.id
    version = aws_launch_template.redis.latest_version
  }
  depends_on = [
    aws_iam_role_policy.redis,
    aws_vpc_endpoint.dynamodb,
    aws_vpc_security_group_ingress_rule.flow,
    aws_vpc_security_group_egress_rule.flow,
    aws_vpc_security_group_egress_rule.dynamodb,
  ]
}

output "cluster" {
  value = {
    group           = local.group
    asg             = aws_autoscaling_group.redis.name
    sentinel_nodes  = [for r in aws_route53_record.node : "${r.fqdn}:26379"]
    redis_port      = 6379
    redis_exporters = [for r in aws_route53_record.node : "${r.fqdn}:9121"]
    node_exporters  = [for r in aws_route53_record.node : "${r.fqdn}:9100"]
  }
}
