# No ACM or Route 53 lookup on the first, HTTP health-only deployment.
data "aws_acm_certificate" "was" {
  count = local.https ? 1 : 0

  domain      = local.domain
  statuses    = ["ISSUED"]
  types       = ["AMAZON_ISSUED"]
  most_recent = true
}

data "aws_route53_zone" "was" {
  count = local.https ? 1 : 0

  name         = local.domain
  private_zone = false
}

resource "aws_lb_listener" "https" {
  count = local.https ? 1 : 0

  load_balancer_arn = aws_lb.app[0].arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = data.aws_acm_certificate.was[0].arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app[0].arn
  }

  tags = var.tags
}

resource "aws_route53_record" "was" {
  count = local.https ? 1 : 0

  zone_id         = data.aws_route53_zone.was[0].zone_id
  name            = local.domain
  type            = "A"
  allow_overwrite = false

  alias {
    name                   = aws_lb.app[0].dns_name
    zone_id                = aws_lb.app[0].zone_id
    evaluate_target_health = true
  }

  depends_on = [aws_ecs_service.app, aws_lb_listener.https]
}
