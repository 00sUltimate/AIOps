resource "aws_security_group" "mongodb" {
  name_prefix = "${local.group}-nodes-"
  vpc_id      = var.vpc_id
}

resource "aws_security_group" "api" {
  name_prefix = "${local.group}-api-"
  vpc_id      = var.vpc_id
}

locals {
  flows = merge({
    data        = { src = var.app_security_group_id, dst = aws_security_group.mongodb.id, port = 27017 }
    replication = { src = aws_security_group.mongodb.id, dst = aws_security_group.mongodb.id, port = 27017 }
    api         = { src = aws_security_group.mongodb.id, dst = aws_security_group.api.id, port = 443 }
    }, var.monitoring_enabled ? {
    mongodb_exporter = { src = var.monitoring_sg_id, dst = aws_security_group.mongodb.id, port = 9216 }
    node_exporter    = { src = var.monitoring_sg_id, dst = aws_security_group.mongodb.id, port = 9100 }
  } : {})
}

resource "aws_vpc_security_group_ingress_rule" "flow" {
  for_each = local.flows

  security_group_id            = each.value.dst
  referenced_security_group_id = each.value.src
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_security_group_egress_rule" "flow" {
  for_each = local.flows

  security_group_id            = each.value.src
  referenced_security_group_id = each.value.dst
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_endpoint" "api" {
  for_each = toset(["secretsmanager", "ec2"])

  vpc_id              = var.vpc_id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = false
  subnet_ids          = [var.data_subnet_id]
  security_group_ids  = [aws_security_group.api.id]
}

# The ENI attachment is exclusive and released by EC2 on termination.
# Its private IP and DNS name survive replacement of the ASG instance.
resource "aws_network_interface" "slot" {
  count           = 3
  subnet_id       = var.data_subnet_id
  security_groups = [aws_security_group.mongodb.id]
  tags            = { Name = "${local.group}-${count.index + 1}" }
  lifecycle {
    ignore_changes = [attachment]
  }
}

resource "aws_route53_zone" "private" {
  name = "${lower(local.group)}.internal"
  vpc {
    vpc_id = var.vpc_id
  }
}

resource "aws_route53_record" "node" {
  count   = 3
  zone_id = aws_route53_zone.private.zone_id
  name    = "node-${count.index + 1}.${aws_route53_zone.private.name}"
  type    = "A"
  ttl     = 60
  records = [aws_network_interface.slot[count.index].private_ip]
}
