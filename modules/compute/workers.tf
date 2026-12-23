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

# 모니터링이 있을 때만 만든다. ID는 첫 적용에서 알 수 없어 목록 길이로 개수를 정한다.
resource "aws_vpc_security_group_ingress_rule" "ecs_host_cadvisor" {
  count = local.deploy_app ? length(var.monitoring_security_group_ids) : 0

  security_group_id            = aws_security_group.ecs_host[0].id
  referenced_security_group_id = var.monitoring_security_group_ids[count.index]
  ip_protocol                  = "tcp"
  from_port                    = 9101
  to_port                      = 9101
}

resource "aws_vpc_security_group_egress_rule" "monitoring_to_ecs_host_cadvisor" {
  count = local.deploy_app ? length(var.monitoring_security_group_ids) : 0

  security_group_id            = var.monitoring_security_group_ids[count.index]
  referenced_security_group_id = aws_security_group.ecs_host[0].id
  ip_protocol                  = "tcp"
  from_port                    = 9101
  to_port                      = 9101
}

resource "aws_launch_template" "ecs_host" {
  for_each = local.deploy_app ? local.worker_groups : {}

  name_prefix   = "${var.name}-ecs-${each.key}-"
  image_id      = data.aws_ssm_parameter.ecs_ami[0].value
  instance_type = "t3.small"

  dynamic "instance_market_options" {
    for_each = each.value.elastic ? [1] : []
    content {
      market_type = "spot"
    }
  }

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

  # cAdvisor가 없으면 덧붙는 것이 없어 user data와 태그가 그대로다.
  user_data = base64encode(join("\n", concat([
    "#!/bin/bash",
    "echo 'ECS_CLUSTER=${aws_ecs_cluster.app[0].name}' >> /etc/ecs/ecs.config",
    "echo 'ECS_AWSVPC_BLOCK_IMDS=true' >> /etc/ecs/ecs.config",
    local.reviewed_was ? "echo 'ECS_ENABLE_AWSLOGS_EXECUTIONROLE_OVERRIDE=true' >> /etc/ecs/ecs.config\n" : "",
    ], [
    for name, exporter in var.cadvisor : templatefile("${path.module}/cadvisor.sh.tftpl", {
      name = name
      run  = "${exporter.options} ${exporter.image} ${exporter.args}"
    })
  ])))

  tag_specifications {
    resource_type = "instance"
    tags = merge(var.tags, { Name = "${var.name}-ecs-host" }, length(var.cadvisor) == 0 ? {} : {
      MetricsRole    = "ecs-host"
      MetricsTargets = join(" ", [for name, exporter in var.cadvisor : "${name}:${exporter.port}"])
    })
  }

  tags = var.tags

  depends_on = [aws_iam_role_policy_attachment.ecs_host, aws_vpc_security_group_egress_rule.ecs_host_https]
}

locals {
  # elastic 그룹만 스팟이고 ECS 가 대수를 조절한다.
  worker_groups = {
    primary = {
      subnet_id = var.primary_app_subnet_id
      minimum   = 1
      maximum   = 1
      elastic   = false
    }
    scale-out = {
      subnet_id = var.scale_out_app_subnet_id
      minimum   = 0
      maximum   = 3
      elastic   = true
    }
  }
}

resource "aws_autoscaling_group" "ecs" {
  for_each = local.deploy_app ? local.worker_groups : {}

  # desired_capacity 는 적지 않는다. 적으면 적용할 때마다 ECS 가 늘린 호스트를 되돌린다.
  name                  = "${var.name}-ecs-${each.key}"
  min_size              = each.value.minimum
  max_size              = each.value.maximum
  vpc_zone_identifier   = [each.value.subnet_id]
  protect_from_scale_in = each.value.elastic

  # capacity provider 연결 전에 등록된 호스트에는 태스크가 놓이지 않을 수 있어, 호스트 기동을 기다리지 않고 바로 연결한다.
  wait_for_capacity_timeout = "0"

  launch_template {
    id      = aws_launch_template.ecs_host[each.key].id
    version = tostring(aws_launch_template.ecs_host[each.key].latest_version)
  }

  # ECS 가 붙이는 태그다. 여기 없으면 다음 적용이 지워 관리형 스케일링이 멈춘다.
  tag {
    key                 = "AmazonECSManaged"
    value               = "true"
    propagate_at_launch = true
  }
}

resource "aws_ecs_capacity_provider" "ecs" {
  for_each = aws_autoscaling_group.ecs

  name = "${var.name}-was-${each.key}"

  auto_scaling_group_provider {
    auto_scaling_group_arn         = each.value.arn
    managed_draining               = "ENABLED"
    managed_termination_protection = local.worker_groups[each.key].elastic ? "ENABLED" : "DISABLED"

    managed_scaling {
      status = local.worker_groups[each.key].elastic ? "ENABLED" : "DISABLED"
      # 생략하면 provider 가 0 을 보내 AWS 기본값 (300초) 이 적용되지 않는다.
      instance_warmup_period = 300
    }
  }

  tags = var.tags
}

resource "aws_ecs_cluster_capacity_providers" "app" {
  count = local.deploy_app ? 1 : 0

  cluster_name       = aws_ecs_cluster.app[0].name
  capacity_providers = values(aws_ecs_capacity_provider.ecs)[*].name
}
