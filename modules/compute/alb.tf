resource "aws_lb" "app" {
  count = local.deploy_app ? 1 : 0

  name_prefix        = "was-"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [var.alb_security_group_id]
  subnets            = var.public_subnet_ids
  tags               = merge(var.tags, { Name = "${var.name}-was" })
}

resource "aws_lb_target_group" "app" {
  count = local.deploy_app ? 1 : 0

  name_prefix = "was-"
  port        = var.app_port
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = var.vpc_id

  health_check {
    protocol = "HTTP"
    path     = var.app_health_path
    matcher  = "200"
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = merge(var.tags, { Name = "${var.name}-was" })
}

resource "aws_lb_listener" "http" {
  count = local.deploy_app ? 1 : 0

  load_balancer_arn = aws_lb.app[0].arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app[0].arn
  }
}
