terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

variable "account_id" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "zone_id" {
  type    = string
  default = "apne2-az1"
}

provider "aws" {
  region              = "ap-northeast-2"
  allowed_account_ids = [var.account_id]
  default_tags {
    tags = { Project = "aiops", Purpose = "data-smoke", ManagedBy = "terraform" }
  }
}

data "aws_ssm_parameter" "ecs" {
  name            = "/aws/service/ecs/optimized-ami/amazon-linux-2023/recommended/image_id"
  with_decryption = false
}

data "aws_ami" "ecs" {
  owners = ["amazon"]
  filter {
    name   = "image-id"
    values = [nonsensitive(data.aws_ssm_parameter.ecs.value)]
  }
}

data "aws_subnet" "tier" {
  for_each             = toset(["app", "data"])
  vpc_id               = var.vpc_id
  availability_zone_id = var.zone_id
  tags                 = { Name = "aiops-${each.key}-private-${var.zone_id}" }
}

locals {
  ip = { for k, s in data.aws_subnet.tier : k => cidrhost(s.cidr_block, 220) }
  ports = {
    app  = [8088]
    data = [5432, 6432, 6379]
  }
  peer    = { app = "data", data = "app" }
  archive = filebase64("${path.module}/.terraform/source.tar.gz")
  scripts = {
    app  = replace(file("${path.module}/app.sh"), "@SOURCE@", local.archive)
    data = file("${path.module}/data.sh")
  }
  boot = { for k, script in local.scripts : k => replace(join("\n", [
    "#!/bin/bash",
    "set -Eeuo pipefail",
    "umask 077",
    "exec >>/var/log/data-smoke.log 2>&1",
    "mark() { echo \"AIOPS $*\" >/dev/console; }",
    "phase=bootstrap",
    "trap 'mark FAIL $phase $LINENO' ERR",
    "shutdown -P +20",
    "mark START ${k}",
    "systemctl start docker",
    "peer=${local.ip[local.peer[k]]}",
    script
  ]), "\r\n", "\n") }
}

resource "aws_security_group" "tier" {
  for_each    = local.ports
  name_prefix = "aiops-smoke-${each.key}-"
  vpc_id      = var.vpc_id
  description = "Disposable private integration test"

  dynamic "ingress" {
    for_each = each.value
    content {
      protocol    = "tcp"
      from_port   = ingress.value
      to_port     = ingress.value
      cidr_blocks = ["${local.ip[local.peer[each.key]]}/32"]
    }
  }
  dynamic "egress" {
    for_each = local.ports[local.peer[each.key]]
    content {
      protocol    = "tcp"
      from_port   = egress.value
      to_port     = egress.value
      cidr_blocks = ["${local.ip[local.peer[each.key]]}/32"]
    }
  }
  dynamic "egress" {
    for_each = each.key == "app" ? [443, 80] : []
    content {
      protocol    = "tcp"
      from_port   = egress.value
      to_port     = egress.value
      cidr_blocks = ["0.0.0.0/0"]
    }
  }
}

resource "aws_instance" "test" {
  for_each                             = local.ports
  ami                                  = data.aws_ami.ecs.id
  instance_type                        = "t3.medium"
  subnet_id                            = data.aws_subnet.tier[each.key].id
  private_ip                           = local.ip[each.key]
  associate_public_ip_address          = false
  vpc_security_group_ids               = [aws_security_group.tier[each.key].id]
  instance_initiated_shutdown_behavior = "terminate"
  user_data                            = local.boot[each.key]
  user_data_replace_on_change          = true
  tags                                 = { Name = "aiops-data-smoke-${each.key}" }
  volume_tags                          = { Name = "aiops-data-smoke-${each.key}" }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  credit_specification {
    cpu_credits = "standard"
  }
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 30
    encrypted             = true
    delete_on_termination = true
  }
  lifecycle {
    precondition {
      condition     = length(base64encode(local.boot[each.key])) <= 21844
      error_message = "EC2 user data must fit within 16 KiB."
    }
  }
}

output "instances" {
  value = { for k, node in aws_instance.test : k => node.id }
}
