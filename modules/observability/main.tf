locals {
  probe_url = var.alb_dns_name == null ? null : "http://${var.alb_dns_name}${var.app_health_path}"
  web_ports = var.enabled ? toset(["80", "443"]) : toset([])
  bootstrap = var.enabled && local.probe_url != null ? replace(templatefile("${path.module}/bootstrap.sh.tftpl", {
    prometheus_config = templatefile("${path.module}/config/prometheus.yml.tftpl", { probe_url = local.probe_url })
    blackbox_config   = file("${path.module}/config/blackbox.yml")
    datasource_config = file("${path.module}/config/grafana-datasource.yml")
    dashboards_config = file("${path.module}/config/grafana-dashboards.yml")
    was_dashboard     = file("${path.module}/config/was-health.json")
  }), "\r\n", "\n") : null
}

data "aws_ssm_parameter" "al2023" {
  count = var.enabled ? 1 : 0

  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_security_group" "monitoring" {
  count = var.enabled ? 1 : 0

  name_prefix = "${var.name}-monitoring-"
  description = "Monitoring host accessed through Session Manager"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-monitoring" })
}

resource "aws_vpc_security_group_egress_rule" "monitoring_web" {
  for_each = local.web_ports

  security_group_id = aws_security_group.monitoring[0].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
}

resource "aws_instance" "monitoring" {
  count = var.enabled ? 1 : 0

  ami                         = data.aws_ssm_parameter.al2023[0].value
  instance_type               = "t3.small"
  subnet_id                   = var.app_subnet_id
  associate_public_ip_address = false
  vpc_security_group_ids      = [aws_security_group.monitoring[0].id]
  iam_instance_profile        = aws_iam_instance_profile.monitoring[0].name
  user_data                   = local.bootstrap
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 20
  }

  tags = merge(var.tags, { Name = "${var.name}-monitoring" })

  depends_on = [aws_iam_role_policy_attachment.monitoring_ssm, aws_vpc_security_group_egress_rule.monitoring_web]

  lifecycle {
    precondition {
      condition     = local.probe_url != null
      error_message = "Enable the WAS Compute runtime with app_image_tag before enabling observability."
    }

    precondition {
      # 16 KiB of raw data uses up to 21846 unpadded Base64 characters.
      condition     = local.bootstrap == null ? true : length(replace(base64encode(local.bootstrap), "=", "")) <= 21846
      error_message = "The monitoring bootstrap exceeds the EC2 user data limit of 16 KiB."
    }
  }
}
