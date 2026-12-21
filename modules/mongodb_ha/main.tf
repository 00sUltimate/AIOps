locals {
  group = "${var.name}-mongodb"
  nodes = [for i, eni in aws_network_interface.slot : {
    eni    = eni.id
    ip     = eni.private_ip
    volume = aws_ebs_volume.data[i].id
    host   = aws_route53_record.node[i].name
  }]
  settings = {
    nodes     = local.nodes
    region    = var.region
    secret    = var.config.secret_arn
    endpoints = { for name, ep in aws_vpc_endpoint.api : name => "https://${ep.dns_entry[0].dns_name}" }
  }
}

data "aws_ami" "mongodb" {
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

# Keep member data independent of both the root disk and ASG churn.
resource "aws_ebs_volume" "data" {
  count             = 3
  availability_zone = var.data_az
  type              = "gp3"
  size              = 20
  encrypted         = true
  tags              = { Name = "${local.group}-${count.index + 1}" }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_launch_template" "mongodb" {
  name_prefix   = "${local.group}-"
  image_id      = data.aws_ami.mongodb.id
  instance_type = "t3.small"
  user_data = base64gzip(replace(templatefile("${path.module}/bootstrap.sh.tftpl", {
    settings = jsonencode(local.settings)
    runtime  = file("${path.module}/runtime.py")
    init     = file("${path.module}/init.js")
  }), "\r\n", "\n"))

  iam_instance_profile {
    name = aws_iam_instance_profile.mongodb.name
  }
  network_interfaces {
    device_index                = 0
    associate_public_ip_address = false
    security_groups             = [aws_security_group.mongodb.id]
  }
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  block_device_mappings {
    device_name = data.aws_ami.mongodb.root_device_name
    ebs {
      encrypted             = true
      volume_type           = "gp3"
      delete_on_termination = true
    }
  }
  tag_specifications {
    resource_type = "instance"
    tags          = { Name = local.group, MongoDBGroup = local.group }
  }

  lifecycle {
    precondition {
      condition     = startswith(var.config.secret_arn, "arn:aws:secretsmanager:${var.region}:")
      error_message = "The MongoDB secret must be in the same region as its private endpoint."
    }
  }
}

resource "aws_autoscaling_group" "mongodb" {
  name                = local.group
  min_size            = 3
  max_size            = 3
  desired_capacity    = 3
  vpc_zone_identifier = [var.data_subnet_id]
  health_check_type   = "EC2"
  enabled_metrics     = ["GroupInServiceInstances"]
  launch_template {
    id      = aws_launch_template.mongodb.id
    version = aws_launch_template.mongodb.latest_version
  }
  depends_on = [
    aws_iam_role_policy.mongodb,
    aws_vpc_security_group_ingress_rule.flow,
    aws_vpc_security_group_egress_rule.flow,
  ]
}

output "cluster" {
  value = {
    replica_set       = "rs0"
    volume_ids        = aws_ebs_volume.data[*].id
    asg               = aws_autoscaling_group.mongodb.name
    members           = [for node in local.nodes : "${node.host}:27017"]
    port              = 27017
    mongodb_exporters = [for node in local.nodes : "${node.host}:9216"]
    node_exporters    = [for node in local.nodes : "${node.host}:9100"]
  }
}
