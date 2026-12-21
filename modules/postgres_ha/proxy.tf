data "aws_ami" "proxy" {
  owners = ["self"]
  filter {
    name   = "image-id"
    values = [var.config.proxy_ami_id]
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

locals {
  proxy_bootstrap = templatefile("${path.module}/proxy.sh.tftpl", {
    settings = jsonencode({
      db_asg      = aws_autoscaling_group.postgres.name
      db_sg       = aws_security_group.ha["db"].id
      region      = var.region
      secret_arn  = var.config.proxy_secret_arn
      secrets_url = "https://${aws_vpc_endpoint.secrets.dns_entry[0].dns_name}"
      ec2_url     = "https://${aws_vpc_endpoint.discovery.dns_entry[0].dns_name}"
    })
    proxy   = file("${path.module}/proxy.py")
    haproxy = file("${path.module}/haproxy.cfg")
  })
}

resource "aws_launch_template" "proxy" {
  name_prefix   = "${local.scope}-proxy-"
  image_id      = data.aws_ami.proxy.id
  instance_type = "t3.micro"
  user_data     = base64encode(replace(local.proxy_bootstrap, "\r\n", "\n"))

  iam_instance_profile {
    name = aws_iam_instance_profile.proxy.name
  }
  network_interfaces {
    device_index                = 0
    associate_public_ip_address = false
    security_groups             = [aws_security_group.ha["proxy"].id]
  }
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  block_device_mappings {
    device_name = data.aws_ami.proxy.root_device_name
    ebs {
      encrypted             = true
      volume_type           = "gp3"
      delete_on_termination = true
    }
  }
}

# Keep one independent replacement group in each data AZ.
resource "aws_autoscaling_group" "proxy" {
  count               = 2
  name                = "${local.scope}-proxy-${count.index + 1}"
  vpc_zone_identifier = [var.data_subnet_ids[count.index]]
  min_size            = 1
  desired_capacity    = 1
  max_size            = 1
  target_group_arns   = [aws_lb_target_group.writer.arn]

  # A DB election briefly makes BOTH proxies unready. Do not recycle them on that signal.
  health_check_type = "EC2"

  launch_template {
    id      = aws_launch_template.proxy.id
    version = tostring(aws_launch_template.proxy.latest_version)
  }
  tag {
    key                 = "Name"
    value               = "${local.scope}-proxy-${count.index + 1}"
    propagate_at_launch = true
  }

  depends_on = [aws_iam_role_policy.proxy, aws_lb_listener.writer]
}
