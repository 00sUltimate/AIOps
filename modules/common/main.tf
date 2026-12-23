locals {
  all_security_groups = {
    alb        = "Public application load balancer"
    app        = "Application workloads in private subnets"
    pgbouncer  = "PostgreSQL connection pooler"
    postgres   = "Private PostgreSQL database"
    redis      = "Private Redis cache"
    nginx      = "Single entry to the data tier"
    mongodb    = "Private MongoDB store of the core"
    monitoring = "Monitoring host accessed through Session Manager"
    core       = "AIOps core reached only by the monitoring host"
  }
  optional_workloads = { redis = var.redis_enabled, nginx = var.nginx_enabled, mongodb = var.mongodb_enabled, monitoring = var.monitoring_enabled, core = var.core_enabled }
  security_groups    = { for workload, description in local.all_security_groups : workload => description if lookup(local.optional_workloads, workload, true) }
  web_workloads      = setintersection(keys(local.security_groups), ["pgbouncer", "postgres", "redis", "nginx", "mongodb", "monitoring", "core"])

  web_ports = toset(["80", "443"])

  # 수집기를 켜지 않은 호스트에도 연다. 듣는 프로세스가 없으면 닿을 것이 없다.
  exporter_ports = { postgres = 9187, pgbouncer = 9127, redis = 9121, nginx = 9113, mongodb = 9216 }
  scrape_connections = merge(
    { monitoring_to_app = { source = "monitoring", destination = "app", port = 8081 } },
    { for workload, port in local.exporter_ports : "monitoring_to_${workload}" => { source = "monitoring", destination = workload, port = port } },
    { for workload in keys(local.exporter_ports) : "monitoring_to_${workload}_node" => { source = "monitoring", destination = workload, port = 9100 } },
    # 모니터링 자신의 cAdvisor는 호스트 안에서 긁으므로 규칙이 없다.
    { for workload in concat(keys(local.exporter_ports), ["core"]) : "monitoring_to_${workload}_cadvisor" => { source = "monitoring", destination = workload, port = 9101 } },
  )

  # 복제본은 primary와 같은 보안 그룹을 쓰므로 그룹 안의 연결을 연다.
  replica_connections = {
    postgres = {
      app_to_nginx_postgres_read = { source = "app", destination = "nginx", port = 5433 }
      postgres_to_postgres       = { source = "postgres", destination = "postgres", port = 5432 }
    }
    redis   = { redis_to_redis = { source = "redis", destination = "redis", port = 6379 } }
    mongodb = { mongodb_to_mongodb = { source = "mongodb", destination = "mongodb", port = 27017 } }
  }

  # WAS 로그는 Nginx를 거쳐서만 MongoDB에 닿는다.
  log_store_connections = {
    app_to_nginx_mongodb = { source = "app", destination = "nginx", port = 27017 }
    nginx_to_mongodb     = { source = "nginx", destination = "mongodb", port = 27017 }
  }

  console_connections = {
    alb_to_grafana    = { source = "alb", destination = "monitoring", port = 3000 }
    alb_to_prometheus = { source = "alb", destination = "monitoring", port = 9090 }
    alb_to_core       = { source = "alb", destination = "core", port = 8080 }
  }

  # 각 연결은 출발지 egress와 목적지 ingress에 같은 포트를 적용한다.
  all_connections = merge(local.scrape_connections, {
    # Alertmanager 웹훅. 콘솔도 같은 포트지만 다른 곳에는 열지 않는다.
    monitoring_to_core = {
      source      = "monitoring"
      destination = "core"
      port        = 8080
    }
    core_to_monitoring = {
      source      = "core"
      destination = "monitoring"
      port        = 9090
    }
    core_to_mongodb = {
      source      = "core"
      destination = "mongodb"
      port        = 27017
    }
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
    app_to_nginx_pgbouncer = {
      source      = "app"
      destination = "nginx"
      port        = 6432
    }
    app_to_nginx_postgres = {
      source      = "app"
      destination = "nginx"
      port        = 5432
    }
    app_to_nginx_redis = {
      source      = "app"
      destination = "nginx"
      port        = 6379
    }
    nginx_to_pgbouncer = {
      source      = "nginx"
      destination = "pgbouncer"
      port        = 6432
    }
    nginx_to_postgres = {
      source      = "nginx"
      destination = "postgres"
      port        = 5432
    }
    nginx_to_redis = {
      source      = "nginx"
      destination = "redis"
      port        = 6379
    }
  }, var.was_log_store_enabled ? local.log_store_connections : {}, var.public_consoles_enabled ? local.console_connections : {}, [for tier, connections in local.replica_connections : connections if contains(var.data_replicas, tier)]...)
  # nginx_exclusive면 앱에서 나가는 내부 연결은 Nginx로 가는 것만 남긴다.
  internal_connections = {
    for name, connection in local.all_connections : name => connection
    if alltrue([for workload in [connection.source, connection.destination] : contains(keys(local.security_groups), workload)]) &&
    !(var.nginx_exclusive && connection.source == "app" && connection.destination != "nginx")
  }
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

# 데이터 · 모니터링 · 코어 호스트는 부팅 때 NAT를 거쳐 패키지 · 이미지 · AWS API를 받는다. 코어는 실행 중에도 AWS API와 LLM을 부른다.
resource "aws_vpc_security_group_egress_rule" "data_web" {
  for_each = {
    for rule in setproduct(local.web_workloads, local.web_ports) :
    "${rule[0]}-${rule[1]}" => { workload = rule[0], port = tonumber(rule[1]) }
  }

  security_group_id = aws_security_group.this[each.value.workload].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
}
