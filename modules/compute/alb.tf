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
    type             = local.https ? "redirect" : (local.reviewed_was ? "fixed-response" : "forward")
    target_group_arn = local.reviewed_was ? null : aws_lb_target_group.app[0].arn

    dynamic "fixed_response" {
      for_each = local.reviewed_was && !local.https ? [1] : []
      content {
        content_type = "text/plain"
        status_code  = "404"
      }
    }

    dynamic "redirect" {
      for_each = local.https ? [1] : []
      content {
        protocol    = "HTTPS"
        host        = local.domain
        port        = "443"
        status_code = "HTTP_301"
      }
    }
  }
}

# Keep the plain HTTP health check on the ALB address working through the HTTPS cutover.
resource "aws_lb_listener_rule" "health" {
  count = local.reviewed_was ? 1 : 0

  listener_arn = aws_lb_listener.http[0].arn
  priority     = 10
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app[0].arn
  }
  condition {
    path_pattern {
      values = [var.app_health_path]
    }
  }
  condition {
    http_request_method {
      values = ["GET"]
    }
  }
  tags = var.tags
}
