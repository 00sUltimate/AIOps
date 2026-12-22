data "aws_partition" "current" {
  count = local.deploy_app ? 1 : 0
}

data "aws_ssm_parameter" "ecs_ami" {
  count = local.deploy_app ? 1 : 0

  name = "/aws/service/ecs/optimized-ami/amazon-linux-2023/recommended/image_id"
}

resource "aws_iam_role_policy_attachment" "ecs_host" {
  count = local.deploy_app ? 1 : 0

  role       = var.app_instance_role_name
  policy_arn = "arn:${data.aws_partition.current[0].partition}:iam::aws:policy/service-role/AmazonEC2ContainerServiceforEC2Role"
}

resource "aws_security_group" "ecs_host" {
  count = local.deploy_app ? 1 : 0

  name_prefix = "${var.name}-ecs-host-"
  description = "Private ECS EC2 hosts"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-ecs-host" })
}

resource "aws_vpc_security_group_egress_rule" "ecs_host_https" {
  count = local.deploy_app ? 1 : 0

  security_group_id = aws_security_group.ecs_host[0].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_launch_template" "ecs_host" {
  count = local.deploy_app ? 1 : 0

  name_prefix   = "${var.name}-ecs-"
  image_id      = data.aws_ssm_parameter.ecs_ami[0].value
  instance_type = "t3.small"

  iam_instance_profile {
    name = var.app_instance_profile_name
  }

  network_interfaces {
    device_index                = 0
    associate_public_ip_address = false
    security_groups             = [aws_security_group.ecs_host[0].id]
  }

  metadata_options {
    http_tokens = "required"
  }

  user_data = base64encode(join("\n", [
    "#!/bin/bash",
    "echo 'ECS_CLUSTER=${aws_ecs_cluster.app[0].name}' >> /etc/ecs/ecs.config",
    "echo 'ECS_AWSVPC_BLOCK_IMDS=true' >> /etc/ecs/ecs.config",
    local.reviewed_was ? "echo 'ECS_ENABLE_AWSLOGS_EXECUTIONROLE_OVERRIDE=true' >> /etc/ecs/ecs.config\n" : "",
  ]))

  tag_specifications {
    resource_type = "instance"
    tags          = merge(var.tags, { Name = "${var.name}-ecs-host" })
  }

  tags = var.tags

  depends_on = [aws_iam_role_policy_attachment.ecs_host, aws_vpc_security_group_egress_rule.ecs_host_https]
}

locals {
  worker_groups = {
    primary = {
      subnet_id = var.primary_app_subnet_id
      initial   = 1
      maximum   = 1
    }
    scale-out = {
      subnet_id = var.scale_out_app_subnet_id
      initial   = 0
      maximum   = 2
    }
  }
}

resource "aws_autoscaling_group" "ecs" {
  for_each = local.deploy_app ? local.worker_groups : {}

  name                = "${var.name}-ecs-${each.key}"
  min_size            = each.value.initial
  desired_capacity    = each.value.initial
  max_size            = each.value.maximum
  vpc_zone_identifier = [each.value.subnet_id]

  launch_template {
    id      = aws_launch_template.ecs_host[0].id
    version = tostring(aws_launch_template.ecs_host[0].latest_version)
  }
}
