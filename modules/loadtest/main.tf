variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "tags" {
  type = map(string)
}

variable "vpc_id" {
  type = string
}

variable "subnet_id" {
  type = string
}

variable "bundle" {
  type    = object({ bucket = string, owner = string })
  default = null

  validation {
    condition = var.bundle == null ? true : (
      can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.bundle.bucket)) &&
      can(regex("^[0-9]{12}$", var.bundle.owner))
    )
    error_message = "Expected a private k6 bucket name and 12-digit AWS account ID."
  }
}

locals {
  host = "${var.name}-loadtest-bastion"
  bootstrap = replace(templatefile("${path.module}/bootstrap.sh.tftpl", {
    health_script = file("${path.module}/health.js")
    bundle        = var.bundle
    sync_script   = file("${path.module}/sync_bundle.py")
    region        = var.region
  }), "\r\n", "\n")
}

data "aws_ssm_parameter" "ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_security_group" "host" {
  name_prefix = "${local.host}-"
  description = "Outbound web traffic only for Session Manager, k6 installation and tests"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = local.host })
}

resource "aws_vpc_security_group_egress_rule" "web" {
  for_each = toset(["80", "443"])

  security_group_id = aws_security_group.host.id
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
}

resource "aws_iam_role" "session" {
  name = "aiops-host-loadtest"
  tags = var.tags
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "session" {
  role = aws_iam_role.session.name
  name = "session-manager"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Resource = "*"
      Action = [
        "ssm:UpdateInstanceInformation",
        "ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel",
        "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel",
      ]
    }]
  })
}

resource "aws_iam_role_policy" "bundle" {
  count = var.bundle == null ? 0 : 1
  role  = aws_iam_role.session.name
  name  = "read-k6-bundle"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "s3:GetObject"
      Resource  = "arn:aws:s3:::${var.bundle.bucket}/k6/current.tar.gz"
      Condition = { StringEquals = { "s3:ResourceAccount" = var.bundle.owner } }
    }]
  })
}

resource "aws_iam_instance_profile" "host" {
  name = aws_iam_role.session.name
  role = aws_iam_role.session.name
  tags = var.tags
}

resource "aws_instance" "host" {
  ami                         = data.aws_ssm_parameter.ami.value
  instance_type               = "t3.small"
  subnet_id                   = var.subnet_id
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.host.id]
  iam_instance_profile        = aws_iam_instance_profile.host.name
  user_data                   = local.bootstrap
  user_data_replace_on_change = true
  tags                        = merge(var.tags, { Name = local.host })

  credit_specification {
    cpu_credits = "standard"
  }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    encrypted             = true
    volume_type           = "gp3"
    volume_size           = 8
    delete_on_termination = true
  }

  depends_on = [aws_iam_role_policy.session, aws_iam_role_policy.bundle, aws_vpc_security_group_egress_rule.web]

  lifecycle {
    ignore_changes = [ami]
  }
}

resource "terraform_data" "ready" {
  triggers_replace = aws_instance.host.id

  provisioner "local-exec" {
    command = "bash ${path.module}/../storage/wait-ready.sh"
    environment = {
      REGION = var.region
      HOSTS  = "loadtest=${aws_instance.host.id}"
    }
  }
}

output "connection" {
  value = {
    instance_id = aws_instance.host.id
    session_url = "https://${var.region}.console.aws.amazon.com/systems-manager/session-manager/${aws_instance.host.id}?region=${var.region}"
  }
  depends_on = [terraform_data.ready]
}
