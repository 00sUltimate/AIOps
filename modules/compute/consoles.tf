# 운영 화면은 호스트 이름마다 ALB 규칙 하나로 연다. 비면 아무것도 만들지 않는다.
resource "aws_lb_target_group" "console" {
  for_each = var.consoles

  name_prefix = "con-"
  port        = each.value.port
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = var.vpc_id

  health_check {
    protocol = "HTTP"
    path     = each.value.health_path
    matcher  = "200"
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = merge(var.tags, { Name = "${var.name}-${each.key}" })
}

resource "aws_lb_target_group_attachment" "console" {
  for_each = var.consoles

  target_group_arn = aws_lb_target_group.console[each.key].arn
  target_id        = each.value.ip
  port             = each.value.port
}

resource "aws_lb_listener_rule" "console" {
  for_each = var.consoles

  listener_arn = aws_lb_listener.https[0].arn
  priority     = each.value.priority
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.console[each.key].arn
  }
  condition {
    host_header {
      values = ["${each.key}.${local.domain}"]
    }
  }
  dynamic "condition" {
    for_each = length(each.value.methods) == 0 ? [] : [each.value.methods]
    content {
      http_request_method {
        values = condition.value
      }
    }
  }
  tags = var.tags
}

# 80 리스너의 기본 동작은 apex 로 보내므로 콘솔 호스트는 같은 호스트의 HTTPS 로 따로 보낸다.
resource "aws_lb_listener_rule" "console_redirect" {
  count = length(var.consoles) == 0 ? 0 : 1

  listener_arn = aws_lb_listener.http[0].arn
  priority     = 20
  action {
    type = "redirect"
    redirect {
      protocol    = "HTTPS"
      host        = "#{host}"
      port        = "443"
      status_code = "HTTP_301"
    }
  }
  condition {
    host_header {
      values = [for name in keys(var.consoles) : "${name}.${local.domain}"]
    }
  }
  tags = var.tags
}

resource "aws_route53_record" "console" {
  for_each = var.consoles

  zone_id         = data.aws_route53_zone.was[0].zone_id
  name            = "${each.key}.${local.domain}"
  type            = "A"
  allow_overwrite = false

  alias {
    name                   = aws_lb.app[0].dns_name
    zone_id                = aws_lb.app[0].zone_id
    evaluate_target_health = true
  }

  depends_on = [aws_lb_listener_rule.console]
}
