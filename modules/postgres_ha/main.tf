locals {
  scope = "${var.name}-postgres-ha"
  bootstrap = templatefile("${path.module}/bootstrap.sh.tftpl", {
    settings = jsonencode({
      scope      = local.scope
      cidr       = var.vpc_cidr
      etcd_hosts = [for host in var.config.etcd_hosts : "${host}:2379"]
      secret_arn = var.config.secret_arn
      region     = var.region
      endpoint   = "https://${aws_vpc_endpoint.secrets.dns_entry[0].dns_name}"
    })
    configure = file("${path.module}/configure.py")
    writer    = file("${path.module}/writer.sh")
  })
}

data "aws_ami" "postgres" {
  owners = ["self"]
  filter {
    name   = "image-id"
    values = [var.config.ami_id]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }
}

resource "aws_launch_template" "postgres" {
  name_prefix   = "${local.scope}-"
  image_id      = data.aws_ami.postgres.id
  instance_type = "t3.small"
  user_data     = base64encode(replace(local.bootstrap, "\r\n", "\n"))

  iam_instance_profile {
    name = aws_iam_instance_profile.postgres.name
  }

  network_interfaces {
    device_index                = 0
    associate_public_ip_address = false
    security_groups             = [aws_security_group.ha["db"].id]
  }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  # Retain each node's encrypted root disk, including PGDATA, for recovery.
  block_device_mappings {
    device_name = data.aws_ami.postgres.root_device_name
    ebs {
      encrypted             = true
      volume_type           = "gp3"
      volume_size           = 30
      delete_on_termination = false
    }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${local.scope}-data" }
  }
}

resource "aws_autoscaling_group" "postgres" {
  name                = local.scope
  vpc_zone_identifier = var.data_subnet_ids
  min_size            = 3
  desired_capacity    = 3
  max_size            = 3

  # /primary intentionally returns 503 on both standbys. Never use ELB health for replacement.
  health_check_type = "EC2"
  target_group_arns = [aws_lb_target_group.writer.arn]

  launch_template {
    id      = aws_launch_template.postgres.id
    version = tostring(aws_launch_template.postgres.latest_version)
  }

  tag {
    key                 = "Name"
    value               = local.scope
    propagate_at_launch = true
  }

  depends_on = [
    aws_iam_role_policy.secret,
    aws_vpc_security_group_ingress_rule.ha,
    aws_vpc_security_group_egress_rule.ha,
    aws_lb_listener.writer
  ]
}

output "cluster" {
  value = {
    asg_name           = aws_autoscaling_group.postgres.name
    pgbouncer_endpoint = { host = aws_lb.writer.dns_name, port = aws_lb_listener.writer.port }
    writer_target_arn  = aws_lb_target_group.writer.arn
  }
}
