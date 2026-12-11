locals {
  enabled = var.ami_ids != null
  hosts = local.enabled ? {
    postgres = {
      ami               = var.ami_ids.postgres
      security_group_id = var.postgres_security_group_id
    }
    pgbouncer = {
      ami               = var.ami_ids.pgbouncer
      security_group_id = var.pgbouncer_security_group_id
    }
  } : {}
}

resource "aws_instance" "data" {
  for_each = local.hosts

  ami                         = each.value.ami
  instance_type               = "t3.micro"
  subnet_id                   = var.data_subnet_id
  associate_public_ip_address = false
  vpc_security_group_ids      = [each.value.security_group_id]

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = merge(var.tags, { Name = "${var.name}-${each.key}" })
}
