resource "aws_lb" "writer" {
  name_prefix                      = "pg-ha-"
  internal                         = true
  load_balancer_type               = "network"
  enable_cross_zone_load_balancing = true
  subnets                          = var.data_subnet_ids
  security_groups                  = [aws_security_group.ha["writer"].id]
  tags                             = { Name = "${local.scope}-writer" }
}

resource "aws_lb_target_group" "writer" {
  name_prefix          = "pg-w-"
  vpc_id               = var.vpc_id
  target_type          = "instance"
  protocol             = "TCP"
  port                 = 6432
  deregistration_delay = 30

  health_check {
    protocol            = "HTTP"
    port                = "8008"
    path                = "/primary"
    matcher             = "200"
    interval            = 10
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_listener" "writer" {
  load_balancer_arn = aws_lb.writer.arn
  protocol          = "TCP"
  port              = 6432

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.writer.arn
  }
}
