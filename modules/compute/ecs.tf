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
  memory                   = local.reviewed_was ? "768" : "256"
  execution_role_arn       = one(aws_iam_role.was_execution[*].arn)

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([merge({
    name      = "was"
    image     = "${local.repository_url}@${data.aws_ecr_image.app[0].image_digest}"
    essential = true
    environment = concat(
      [{ name = local.reviewed_was ? "SERVER_PORT" : "PORT", value = tostring(var.app_port) }],
      local.reviewed_was && var.was_db_url != null ? [{ name = "DB_URL", value = var.was_db_url }] : [],
      local.reviewed_was && var.was_db_direct_url != null ? [{ name = "DB_DIRECT_URL", value = var.was_db_direct_url }] : [],
      local.reviewed_was && var.was_redis_endpoint != null ? [
        { name = "REDIS_HOST", value = var.was_redis_endpoint.host },
        { name = "REDIS_PORT", value = tostring(var.was_redis_endpoint.port) }
      ] : []
    )
    portMappings = [{
      containerPort = var.app_port
      protocol      = "tcp"
    }]
  }, local.was_startup)])

  tags = var.tags
}

resource "aws_ecs_service" "app" {
  count = local.deploy_app ? 1 : 0

  name                              = "${var.name}-was"
  cluster                           = aws_ecs_cluster.app[0].arn
  task_definition                   = aws_ecs_task_definition.app[0].arn
  launch_type                       = "EC2"
  desired_count                     = 2
  health_check_grace_period_seconds = local.reviewed_was ? 180 : 60
  wait_for_steady_state             = true

  # 한쪽 호스트가 늦게 등록되거나 교체되면 spread 만으로는 두 태스크가 한 AZ 에 남는다.
  availability_zone_rebalancing = "ENABLED"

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
    # 생성 뒤의 태스크 수는 코어가 조정한다.
    ignore_changes = [desired_count]
  }

  depends_on = [
    aws_lb_listener.http, aws_lb_listener_rule.health, aws_lb_listener.https,
    aws_autoscaling_group.ecs, aws_iam_role_policy.was_execution,
  ]
}
