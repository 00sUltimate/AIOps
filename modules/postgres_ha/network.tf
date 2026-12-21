resource "aws_security_group" "ha" {
  for_each    = toset(["writer", "db", "secrets"])
  vpc_id      = var.vpc_id
  name_prefix = "${local.scope}-${each.key}-"
  tags        = { Name = "${local.scope}-${each.key}" }
}

locals {
  groups = merge({ for key, sg in aws_security_group.ha : key => sg.id }, {
    app  = var.app_security_group_id
    etcd = var.config.etcd_security_group_id
  })
  paths = {
    app_writer  = { from = "app", to = "writer", port = 6432 }
    pool        = { from = "writer", to = "db", port = 6432 }
    leader      = { from = "writer", to = "db", port = 8008 }
    replication = { from = "db", to = "db", port = 5432 }
    patroni     = { from = "db", to = "db", port = 8008 }
    etcd        = { from = "db", to = "etcd", port = 2379 }
    secrets     = { from = "db", to = "secrets", port = 443 }
  }
}

resource "aws_vpc_security_group_ingress_rule" "ha" {
  for_each                     = local.paths
  security_group_id            = local.groups[each.value.to]
  referenced_security_group_id = local.groups[each.value.from]
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_security_group_egress_rule" "ha" {
  for_each                     = local.paths
  security_group_id            = local.groups[each.value.from]
  referenced_security_group_id = local.groups[each.value.to]
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}
