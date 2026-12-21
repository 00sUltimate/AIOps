resource "aws_security_group" "redis" {
  name_prefix = "${local.group}-nodes-"
  vpc_id      = var.vpc_id
}

resource "aws_security_group" "api" {
  name_prefix = "${local.group}-api-"
  vpc_id      = var.vpc_id
}

locals {
  flows = merge({
    data        = { src = var.app_security_group_id, dst = aws_security_group.redis.id, port = 6379 }
    discover    = { src = var.app_security_group_id, dst = aws_security_group.redis.id, port = 26379 }
    replication = { src = aws_security_group.redis.id, dst = aws_security_group.redis.id, port = 6379 }
    election    = { src = aws_security_group.redis.id, dst = aws_security_group.redis.id, port = 26379 }
    api         = { src = aws_security_group.redis.id, dst = aws_security_group.api.id, port = 443 }
    }, var.monitoring_enabled ? {
    redis_exporter = { src = var.monitoring_sg_id, dst = aws_security_group.redis.id, port = 9121 }
    node_exporter  = { src = var.monitoring_sg_id, dst = aws_security_group.redis.id, port = 9100 }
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

resource "aws_vpc_endpoint" "dynamodb" {
  vpc_id            = var.vpc_id
  service_name      = "com.amazonaws.${var.region}.dynamodb"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [var.data_route_table_id]
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow", Principal = "*", Action = "dynamodb:PutItem"
      Resource  = aws_dynamodb_table.bootstrap.arn
      Condition = { ArnEquals = { "aws:PrincipalArn" = aws_iam_role.redis.arn } }
    }]
  })
}

resource "aws_vpc_security_group_egress_rule" "dynamodb" {
  security_group_id = aws_security_group.redis.id
  prefix_list_id    = aws_vpc_endpoint.dynamodb.prefix_list_id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

# The ENI attachment is exclusive and released by EC2 on termination.
# Its private IP and DNS name survive replacement of the ASG instance.
resource "aws_network_interface" "slot" {
  count           = 3
  subnet_id       = var.data_subnet_id
  security_groups = [aws_security_group.redis.id]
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
