resource "aws_ecs_cluster" "app" {
  count = local.deploy_app ? 1 : 0

  name = "${var.name}-was"
  tags = var.tags
}

resource "aws_ecs_task_definition" "app" {
  count = local.deploy_app ? 1 : 0

  # Keep the last completed revision available for ECS circuit breaker rollback.
  skip_destroy             = true
  family                   = "${var.name}-was"
  network_mode             = "awsvpc"
  requires_compatibilities = ["EC2"]
  cpu                      = local.reviewed_was ? "512" : "256"
  # 전달기 몫을 더해도 t3.small 한 대에 태스크 2개가 들어가야 한다.
  memory             = local.log_forwarder != null ? "864" : local.reviewed_was ? "768" : "256"
  execution_role_arn = one(aws_iam_role.was_execution[*].arn)

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode(concat([merge({
    name      = "was"
    image     = "${local.repository_url}@${data.aws_ecr_image.app[0].image_digest}"
    essential = true
    environment = concat(
      [{ name = local.reviewed_was ? "SERVER_PORT" : "PORT", value = tostring(var.app_port) }],
      local.reviewed_was && var.was_db_url != null ? [{ name = "DB_URL", value = var.was_db_url }] : [],
      local.reviewed_was && var.was_db_direct_url != null ? [{ name = "DB_DIRECT_URL", value = var.was_db_direct_url }] : [],
      local.reviewed_was && var.was_db_read_url != null ? [{ name = "DB_READ_URL", value = var.was_db_read_url }] : [],
      local.reviewed_was && var.was_redis_endpoint != null ? [
        { name = "REDIS_HOST", value = var.was_redis_endpoint.host },
        { name = "REDIS_PORT", value = tostring(var.was_redis_endpoint.port) }
      ] : [],
      local.log_forwarder_was_environment
    )
    portMappings = [{
      containerPort = var.app_port
      protocol      = "tcp"
    }]
  }, local.was_startup)], local.log_forwarder_containers))

  tags = var.tags
}

resource "aws_ecs_service" "app" {
  count = local.deploy_app ? 1 : 0

  name                              = "${var.name}-was"
  cluster                           = aws_ecs_cluster.app[0].arn
  task_definition                   = aws_ecs_task_definition.app[0].arn
  desired_count                     = 1
  health_check_grace_period_seconds = local.reviewed_was ? 180 : 60
  wait_for_steady_state             = true

  # AZ 마다 호스트 그룹이 하나라 재조정이 아래 그룹 배분과 부딪친다.
  availability_zone_rebalancing = "DISABLED"

  capacity_provider_strategy {
    capacity_provider = aws_ecs_capacity_provider.ecs["primary"].name
    base              = 1
    weight            = 1
  }

  capacity_provider_strategy {
    capacity_provider = aws_ecs_capacity_provider.ecs["scale-out"].name
    weight            = 1000
  }

  ordered_placement_strategy {
    type  = "spread"
    field = "attribute:ecs.availability-zone"
  }

  network_configuration {
    subnets          = [var.primary_app_subnet_id, var.scale_out_app_subnet_id]
    security_groups  = [var.app_security_group_id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.app[0].arn
    container_name   = "was"
    container_port   = var.app_port
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  tags = var.tags

  lifecycle {
    # 생성 뒤의 태스크 수는 아래 오토 스케일링이 조정한다.
    ignore_changes = [desired_count]
  }

  # 서비스는 provider 이름만 참조하므로, 클러스터 연결보다 늦게 만들고 먼저 지우는 순서는 aws_ecs_cluster_capacity_providers.app 이 지킨다.
  depends_on = [
    aws_lb_listener.http, aws_lb_listener_rule.health, aws_lb_listener.https,
    aws_ecs_cluster_capacity_providers.app, aws_iam_role_policy.was_execution,
  ]
}

resource "aws_appautoscaling_target" "was" {
  count = local.deploy_app ? 1 : 0

  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.app[0].name}/${aws_ecs_service.app[0].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = 1
  max_capacity       = 4
  tags               = var.tags

  lifecycle {
    # 생성 뒤의 최대치는 코어가 올린다.
    ignore_changes = [max_capacity]
    # 서비스가 교체되면 AWS의 대상은 사라지는데 이름은 그대로라 계획에 변경이 나오지 않는다. 태스크 정의 갱신에는 교체되지 않게 id만 본다.
    replace_triggered_by = [aws_ecs_service.app[0].id]
  }
}

resource "aws_appautoscaling_policy" "was_cpu" {
  count = local.deploy_app ? 1 : 0

  name               = "${var.name}-was-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.was[0].service_namespace
  resource_id        = aws_appautoscaling_target.was[0].resource_id
  scalable_dimension = aws_appautoscaling_target.was[0].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value = 60
    # 생략하면 provider 가 0 을 보내 AWS 기본값 (300초) 이 적용되지 않는다.
    scale_in_cooldown  = 300
    scale_out_cooldown = 300

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }

  lifecycle {
    # 대상을 지우면 AWS가 정책도 함께 지운다.
    replace_triggered_by = [aws_appautoscaling_target.was[0].arn]
  }
}
