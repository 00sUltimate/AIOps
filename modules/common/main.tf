locals {
  all_security_groups = {
    alb       = "Public application load balancer"
    app       = "Application workloads in private subnets"
    pgbouncer = "PostgreSQL connection pooler"
    postgres  = "Private PostgreSQL database"
    redis     = "Private Redis cache"
  }
  security_groups = { for workload, description in local.all_security_groups : workload => description if var.redis_enabled || workload != "redis" }
  data_workloads  = setintersection(keys(local.security_groups), ["pgbouncer", "postgres", "redis"])

  web_ports = toset(["80", "443"])

  # 각 연결은 출발지 egress와 목적지 ingress에 같은 포트를 적용한다.
  all_connections = {
    alb_to_app = {
      source      = "alb"
      destination = "app"
      port        = var.app_port
    }
    app_to_pgbouncer = {
      source      = "app"
      destination = "pgbouncer"
      port        = 6432
    }
    # WAS의 Flyway · Spring Batch 메타 직결 풀 (DB_DIRECT_URL) 용
    app_to_postgres = {
      source      = "app"
      destination = "postgres"
      port        = 5432
    }
    pgbouncer_to_postgres = {
      source      = "pgbouncer"
      destination = "postgres"
      port        = 5432
    }
    app_to_redis = {
      source      = "app"
      destination = "redis"
      port        = 6379
    }
  }
  internal_connections = { for name, connection in local.all_connections : name => connection if contains(keys(local.security_groups), connection.destination) }
}

resource "aws_security_group" "this" {
  for_each = local.security_groups

  name_prefix = "${var.name}-${each.key}-"
  description = each.value
  vpc_id      = var.vpc_id

  tags = merge(var.tags, { Name = "${var.name}-${each.key}" })
}

resource "aws_vpc_security_group_ingress_rule" "alb_public" {
  for_each = local.web_ports

  security_group_id = aws_security_group.this["alb"].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
}

resource "aws_vpc_security_group_ingress_rule" "internal" {
  for_each = local.internal_connections

  security_group_id            = aws_security_group.this[each.value.destination].id
  referenced_security_group_id = aws_security_group.this[each.value.source].id
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_security_group_egress_rule" "internal" {
  for_each = local.internal_connections

  security_group_id            = aws_security_group.this[each.value.source].id
  referenced_security_group_id = aws_security_group.this[each.value.destination].id
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_security_group_egress_rule" "app_web" {
  for_each = local.web_ports

  security_group_id = aws_security_group.this["app"].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
}

# 데이터 호스트는 부팅 때 NAT를 거쳐 패키지 · 이미지 · AWS API를 받는다.
resource "aws_vpc_security_group_egress_rule" "data_web" {
  for_each = {
    for rule in setproduct(local.data_workloads, local.web_ports) :
    "${rule[0]}-${rule[1]}" => { workload = rule[0], port = tonumber(rule[1]) }
  }

  security_group_id = aws_security_group.this[each.value.workload].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
}
