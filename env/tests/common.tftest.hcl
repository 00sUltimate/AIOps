mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }
}

run "common_security" {
  module {
    source = "../modules/common"
  }

  variables {
    name     = "aiops"
    vpc_id   = "vpc-0123456789abcdef0"
    app_port = 8081
  }

  assert {
    condition = (
      toset(keys(output.security_group_ids)) == toset(["alb", "app", "pgbouncer", "postgres"]) &&
      alltrue([for group in aws_security_group.this : group.vpc_id == "vpc-0123456789abcdef0"])
    )
    error_message = "All four workload security groups must be created in the supplied VPC."
  }

  assert {
    condition = (
      toset(keys(aws_vpc_security_group_ingress_rule.alb_public)) == toset(["80", "443"]) &&
      alltrue([
        for port, rule in aws_vpc_security_group_ingress_rule.alb_public :
        rule.security_group_id == output.security_group_ids.alb && rule.cidr_ipv4 == "0.0.0.0/0" &&
        rule.ip_protocol == "tcp" && rule.from_port == tonumber(port) && rule.to_port == tonumber(port)
      ]) &&
      toset(keys(aws_vpc_security_group_egress_rule.app_web)) == toset(["80", "443"]) &&
      alltrue([
        for port, rule in aws_vpc_security_group_egress_rule.app_web :
        rule.security_group_id == output.security_group_ids.app && rule.cidr_ipv4 == "0.0.0.0/0" &&
        rule.ip_protocol == "tcp" && rule.from_port == tonumber(port) && rule.to_port == tonumber(port)
      ]) &&
      toset(keys(aws_vpc_security_group_egress_rule.data_web)) == toset(["pgbouncer-80", "pgbouncer-443", "postgres-80", "postgres-443"]) &&
      alltrue([
        for name, rule in aws_vpc_security_group_egress_rule.data_web :
        rule.security_group_id == output.security_group_ids[split("-", name)[0]] && rule.cidr_ipv4 == "0.0.0.0/0" &&
        rule.ip_protocol == "tcp" && rule.from_port == tonumber(split("-", name)[1]) && rule.to_port == rule.from_port
      ])
    )
    error_message = "Public IPv4 rules must be limited to ALB ingress and app and data host web egress on TCP 80 and 443."
  }

  assert {
    condition = (
      {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
        } == {
        alb_to_app            = "${output.security_group_ids.alb}->${output.security_group_ids.app}:tcp:8081-8081"
        app_to_pgbouncer      = "${output.security_group_ids.app}->${output.security_group_ids.pgbouncer}:tcp:6432-6432"
        app_to_postgres       = "${output.security_group_ids.app}->${output.security_group_ids.postgres}:tcp:5432-5432"
        pgbouncer_to_postgres = "${output.security_group_ids.pgbouncer}->${output.security_group_ids.postgres}:tcp:5432-5432"
      } &&
      keys(aws_vpc_security_group_egress_rule.internal) == keys(aws_vpc_security_group_ingress_rule.internal) &&
      alltrue([
        for name, rule in aws_vpc_security_group_egress_rule.internal :
        rule.security_group_id == aws_vpc_security_group_ingress_rule.internal[name].referenced_security_group_id &&
        rule.referenced_security_group_id == aws_vpc_security_group_ingress_rule.internal[name].security_group_id &&
        rule.ip_protocol == "tcp" && rule.from_port == aws_vpc_security_group_ingress_rule.internal[name].from_port &&
        rule.to_port == aws_vpc_security_group_ingress_rule.internal[name].to_port
      ])
    )
    error_message = "Internal connections must be authorized on both endpoints, with app-to-PostgreSQL only on 5432."
  }

  assert {
    condition = (
      one(jsondecode(aws_iam_role.app_ssm.assume_role_policy).Statement).Principal.Service == "ec2.amazonaws.com" &&
      aws_iam_role_policy_attachment.app_ssm.role == aws_iam_role.app_ssm.name &&
      aws_iam_role_policy_attachment.app_ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" &&
      aws_iam_instance_profile.app_ssm.role == aws_iam_role.app_ssm.name &&
      output.app_instance_profile_name == aws_iam_instance_profile.app_ssm.name
    )
    error_message = "The app instance profile must use the EC2 role with the Systems Manager core policy."
  }
}

run "common_security_with_redis" {
  module {
    source = "../modules/common"
  }

  variables {
    name          = "aiops"
    vpc_id        = "vpc-0123456789abcdef0"
    redis_enabled = true
  }

  assert {
    condition = (
      toset(keys(output.security_group_ids)) == toset(["alb", "app", "pgbouncer", "postgres", "redis"]) &&
      aws_vpc_security_group_ingress_rule.internal["app_to_redis"].referenced_security_group_id == output.security_group_ids.app &&
      aws_vpc_security_group_ingress_rule.internal["app_to_redis"].security_group_id == output.security_group_ids.redis &&
      aws_vpc_security_group_ingress_rule.internal["app_to_redis"].from_port == 6379 &&
      aws_vpc_security_group_ingress_rule.internal["app_to_redis"].to_port == 6379 &&
      aws_vpc_security_group_egress_rule.internal["app_to_redis"].security_group_id == output.security_group_ids.app &&
      aws_vpc_security_group_egress_rule.internal["app_to_redis"].referenced_security_group_id == output.security_group_ids.redis &&
      length([for rule in aws_vpc_security_group_ingress_rule.internal : rule if rule.security_group_id == output.security_group_ids.redis]) == 1 &&
      toset([for name, rule in aws_vpc_security_group_egress_rule.data_web : name if rule.security_group_id == output.security_group_ids.redis]) == toset(["redis-80", "redis-443"])
    )
    error_message = "Redis must accept 6379 only from the app and reach the web only on TCP 80 and 443."
  }
}

run "common_security_with_nginx" {
  module {
    source = "../modules/common"
  }

  variables {
    name          = "aiops"
    vpc_id        = "vpc-0123456789abcdef0"
    redis_enabled = true
    nginx_enabled = true
  }

  # WAS 배포가 롤백되면 옛 태스크가 직접 주소로 돌아오므로 직접 규칙이 남아 있어야 한다.
  assert {
    condition = (
      {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.from_port}-${rule.to_port}"
        } == {
        alb_to_app             = "${output.security_group_ids.alb}->${output.security_group_ids.app}:8080-8080"
        app_to_nginx_pgbouncer = "${output.security_group_ids.app}->${output.security_group_ids.nginx}:6432-6432"
        app_to_nginx_postgres  = "${output.security_group_ids.app}->${output.security_group_ids.nginx}:5432-5432"
        app_to_nginx_redis     = "${output.security_group_ids.app}->${output.security_group_ids.nginx}:6379-6379"
        app_to_pgbouncer       = "${output.security_group_ids.app}->${output.security_group_ids.pgbouncer}:6432-6432"
        app_to_postgres        = "${output.security_group_ids.app}->${output.security_group_ids.postgres}:5432-5432"
        app_to_redis           = "${output.security_group_ids.app}->${output.security_group_ids.redis}:6379-6379"
        nginx_to_pgbouncer     = "${output.security_group_ids.nginx}->${output.security_group_ids.pgbouncer}:6432-6432"
        nginx_to_postgres      = "${output.security_group_ids.nginx}->${output.security_group_ids.postgres}:5432-5432"
        nginx_to_redis         = "${output.security_group_ids.nginx}->${output.security_group_ids.redis}:6379-6379"
        pgbouncer_to_postgres  = "${output.security_group_ids.pgbouncer}->${output.security_group_ids.postgres}:5432-5432"
      } &&
      {
        for name, rule in aws_vpc_security_group_egress_rule.internal : name =>
        "${rule.security_group_id}->${rule.referenced_security_group_id}:${rule.from_port}-${rule.to_port}"
        } == {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.from_port}-${rule.to_port}"
      } &&
      toset([for name, rule in aws_vpc_security_group_egress_rule.data_web : name if rule.security_group_id == output.security_group_ids.nginx]) == toset(["nginx-80", "nginx-443"])
    )
    error_message = "Nginx alone must add its six connections and keep the three direct app connections."
  }
}

run "common_security_with_exclusive_nginx" {
  module {
    source = "../modules/common"
  }

  variables {
    name            = "aiops"
    vpc_id          = "vpc-0123456789abcdef0"
    redis_enabled   = true
    nginx_enabled   = true
    nginx_exclusive = true
  }

  # 전체 맵을 비교해 앱에서 PgBouncer · PostgreSQL · Redis로 직접 가는 규칙이 남으면 실패한다.
  assert {
    condition = (
      {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.from_port}-${rule.to_port}"
        } == {
        alb_to_app             = "${output.security_group_ids.alb}->${output.security_group_ids.app}:8080-8080"
        app_to_nginx_pgbouncer = "${output.security_group_ids.app}->${output.security_group_ids.nginx}:6432-6432"
        app_to_nginx_postgres  = "${output.security_group_ids.app}->${output.security_group_ids.nginx}:5432-5432"
        app_to_nginx_redis     = "${output.security_group_ids.app}->${output.security_group_ids.nginx}:6379-6379"
        nginx_to_pgbouncer     = "${output.security_group_ids.nginx}->${output.security_group_ids.pgbouncer}:6432-6432"
        nginx_to_postgres      = "${output.security_group_ids.nginx}->${output.security_group_ids.postgres}:5432-5432"
        nginx_to_redis         = "${output.security_group_ids.nginx}->${output.security_group_ids.redis}:6379-6379"
        pgbouncer_to_postgres  = "${output.security_group_ids.pgbouncer}->${output.security_group_ids.postgres}:5432-5432"
      } &&
      {
        for name, rule in aws_vpc_security_group_egress_rule.internal : name =>
        "${rule.security_group_id}->${rule.referenced_security_group_id}:${rule.from_port}-${rule.to_port}"
        } == {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.from_port}-${rule.to_port}"
      } &&
      toset([for name, rule in aws_vpc_security_group_egress_rule.data_web : name if rule.security_group_id == output.security_group_ids.nginx]) == toset(["nginx-80", "nginx-443"])
    )
    error_message = "With an exclusive Nginx the app must reach the data tier only through Nginx, on both endpoints of every connection."
  }
}

run "common_security_with_mongodb" {
  module {
    source = "../modules/common"
  }

  variables {
    name            = "aiops"
    vpc_id          = "vpc-0123456789abcdef0"
    mongodb_enabled = true
  }

  assert {
    condition = (
      toset(keys(output.security_group_ids)) == toset(["alb", "app", "pgbouncer", "postgres", "mongodb"]) &&
      toset(output.internal_connections) == toset(["alb_to_app", "app_to_pgbouncer", "app_to_postgres", "pgbouncer_to_postgres"]) &&
      length([for rule in aws_vpc_security_group_ingress_rule.internal : rule if rule.security_group_id == output.security_group_ids.mongodb]) == 0 &&
      toset([for name, rule in aws_vpc_security_group_egress_rule.data_web : name if rule.security_group_id == output.security_group_ids.mongodb]) == toset(["mongodb-80", "mongodb-443"])
    )
    error_message = "MongoDB must accept no connection yet and reach only the web on TCP 80 and 443."
  }
}

run "common_security_with_monitoring" {
  module {
    source = "../modules/common"
  }

  variables {
    name               = "aiops"
    vpc_id             = "vpc-0123456789abcdef0"
    redis_enabled      = true
    nginx_enabled      = true
    mongodb_enabled    = true
    monitoring_enabled = true
  }

  assert {
    condition = (
      {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
        if rule.referenced_security_group_id == output.security_group_ids.monitoring
        } == {
        monitoring_to_app                = "${output.security_group_ids.app}:tcp:8081-8081"
        monitoring_to_mongodb            = "${output.security_group_ids.mongodb}:tcp:9216-9216"
        monitoring_to_mongodb_cadvisor   = "${output.security_group_ids.mongodb}:tcp:9101-9101"
        monitoring_to_mongodb_node       = "${output.security_group_ids.mongodb}:tcp:9100-9100"
        monitoring_to_nginx              = "${output.security_group_ids.nginx}:tcp:9113-9113"
        monitoring_to_nginx_cadvisor     = "${output.security_group_ids.nginx}:tcp:9101-9101"
        monitoring_to_nginx_node         = "${output.security_group_ids.nginx}:tcp:9100-9100"
        monitoring_to_pgbouncer          = "${output.security_group_ids.pgbouncer}:tcp:9127-9127"
        monitoring_to_pgbouncer_cadvisor = "${output.security_group_ids.pgbouncer}:tcp:9101-9101"
        monitoring_to_pgbouncer_node     = "${output.security_group_ids.pgbouncer}:tcp:9100-9100"
        monitoring_to_postgres           = "${output.security_group_ids.postgres}:tcp:9187-9187"
        monitoring_to_postgres_cadvisor  = "${output.security_group_ids.postgres}:tcp:9101-9101"
        monitoring_to_postgres_node      = "${output.security_group_ids.postgres}:tcp:9100-9100"
        monitoring_to_redis              = "${output.security_group_ids.redis}:tcp:9121-9121"
        monitoring_to_redis_cadvisor     = "${output.security_group_ids.redis}:tcp:9101-9101"
        monitoring_to_redis_node         = "${output.security_group_ids.redis}:tcp:9100-9100"
      } &&
      {
        for name, rule in aws_vpc_security_group_egress_rule.internal : name =>
        "${rule.security_group_id}->${rule.referenced_security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
        } == {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
      }
    )
    error_message = "The monitoring host must reach exactly the sixteen metrics ports, on both endpoints of every connection."
  }

  # 키가 바뀌면 배포된 규칙이 삭제 · 재생성된다. 모니터링으로 들어가는 규칙도 아직 없다.
  assert {
    condition = (
      toset([for name in output.internal_connections : name if !startswith(name, "monitoring_to_")]) == toset([
        "alb_to_app", "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis", "app_to_pgbouncer", "app_to_postgres",
        "app_to_redis", "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis", "pgbouncer_to_postgres",
      ]) &&
      length([for rule in aws_vpc_security_group_ingress_rule.internal : rule if rule.security_group_id == output.security_group_ids.monitoring]) == 0 &&
      toset([for name, rule in aws_vpc_security_group_egress_rule.data_web : name if rule.security_group_id == output.security_group_ids.monitoring]) == toset(["monitoring-80", "monitoring-443"])
    )
    error_message = "Monitoring must keep the existing rules, accept no connection yet and reach only the web beyond the metrics ports."
  }
}

run "common_security_with_monitoring_alone" {
  module {
    source = "../modules/common"
  }

  variables {
    name               = "aiops"
    vpc_id             = "vpc-0123456789abcdef0"
    monitoring_enabled = true
  }

  assert {
    condition = (
      toset(keys(output.security_group_ids)) == toset(["alb", "app", "pgbouncer", "postgres", "monitoring"]) &&
      toset(output.internal_connections) == toset([
        "alb_to_app", "app_to_pgbouncer", "app_to_postgres", "pgbouncer_to_postgres", "monitoring_to_app",
        "monitoring_to_pgbouncer", "monitoring_to_pgbouncer_node", "monitoring_to_postgres", "monitoring_to_postgres_node",
        "monitoring_to_pgbouncer_cadvisor", "monitoring_to_postgres_cadvisor",
      ])
    )
    error_message = "A disabled workload must have no metrics rule."
  }
}

run "common_security_with_core" {
  module {
    source = "../modules/common"
  }

  variables {
    name               = "aiops"
    vpc_id             = "vpc-0123456789abcdef0"
    mongodb_enabled    = true
    monitoring_enabled = true
    core_enabled       = true
  }

  # 이름이 아니라 코어 보안 그룹에 붙은 규칙 전부를 본다.
  assert {
    condition = (
      {
        for name, rule in merge(aws_vpc_security_group_ingress_rule.internal, aws_vpc_security_group_ingress_rule.alb_public) : name =>
        "${rule.referenced_security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
        if rule.security_group_id == output.security_group_ids.core
        } == {
        monitoring_to_core          = "${output.security_group_ids.monitoring}:tcp:8080-8080"
        monitoring_to_core_cadvisor = "${output.security_group_ids.monitoring}:tcp:9101-9101"
      } &&
      {
        for name, rule in aws_vpc_security_group_egress_rule.internal : name =>
        "${rule.referenced_security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
        if rule.security_group_id == output.security_group_ids.core
        } == {
        core_to_monitoring = "${output.security_group_ids.monitoring}:tcp:9090-9090"
        core_to_mongodb    = "${output.security_group_ids.mongodb}:tcp:27017-27017"
      } &&
      toset([for name, rule in aws_vpc_security_group_egress_rule.data_web : name if rule.security_group_id == output.security_group_ids.core]) == toset(["core-80", "core-443"])
    )
    error_message = "The core must accept only the webhook from the monitoring host and reach only Prometheus, MongoDB and the web."
  }

  # 위 단언은 이름을 아는 리소스만 본다. 다른 리소스로 여는 ingress는 소스로 막는다.
  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.internal) > 0 &&
      regexall("\"aws_vpc_security_group_ingress_rule\" \"([^\"]+)\"", file("../modules/common/main.tf"))[*][0] == tolist(["alb_public", "internal"]) &&
      !can(regex("aws_security_group_rule|\\bingress\\s*(\\{|=)", file("../modules/common/main.tf")))
    )
    error_message = "A new kind of ingress rule must be added to the core assertion above."
  }

  assert {
    condition = (
      aws_vpc_security_group_egress_rule.internal["monitoring_to_core"].security_group_id == output.security_group_ids.monitoring &&
      aws_vpc_security_group_ingress_rule.internal["core_to_monitoring"].security_group_id == output.security_group_ids.monitoring &&
      aws_vpc_security_group_ingress_rule.internal["core_to_mongodb"].security_group_id == output.security_group_ids.mongodb
    )
    error_message = "Every core connection must also be opened on the other endpoint."
  }
}

# 앱에서 Nginx로 가는 읽기 규칙은 nginx_exclusive에서도 남아야 한다.
run "common_security_with_replicas" {
  module {
    source = "../modules/common"
  }

  variables {
    name            = "aiops"
    vpc_id          = "vpc-0123456789abcdef0"
    redis_enabled   = true
    nginx_enabled   = true
    mongodb_enabled = true
    nginx_exclusive = true
    data_replicas   = ["postgres", "redis", "mongodb"]
  }

  assert {
    condition = (
      {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
        if !contains([
          "alb_to_app", "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis",
          "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis", "pgbouncer_to_postgres",
        ], name)
        } == {
        app_to_nginx_postgres_read = "${output.security_group_ids.app}->${output.security_group_ids.nginx}:tcp:5433-5433"
        postgres_to_postgres       = "${output.security_group_ids.postgres}->${output.security_group_ids.postgres}:tcp:5432-5432"
        redis_to_redis             = "${output.security_group_ids.redis}->${output.security_group_ids.redis}:tcp:6379-6379"
        mongodb_to_mongodb         = "${output.security_group_ids.mongodb}->${output.security_group_ids.mongodb}:tcp:27017-27017"
      } &&
      {
        for name, rule in aws_vpc_security_group_egress_rule.internal : name =>
        "${rule.security_group_id}->${rule.referenced_security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
        } == {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
      }
    )
    error_message = "Replicas must add only the connection to their primary, plus the PostgreSQL read port of Nginx, on both endpoints."
  }
}

# 로그 경로도 nginx_exclusive에서 남아야 하고, 앱에서 MongoDB로 직접 가는 규칙은 어느 쪽에도 없어야 한다.
run "common_security_with_log_store" {
  module {
    source = "../modules/common"
  }

  variables {
    name                  = "aiops"
    vpc_id                = "vpc-0123456789abcdef0"
    redis_enabled         = true
    nginx_enabled         = true
    mongodb_enabled       = true
    nginx_exclusive       = true
    was_log_store_enabled = true
  }

  assert {
    condition = (
      {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
        if !contains([
          "alb_to_app", "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis",
          "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis", "pgbouncer_to_postgres",
        ], name)
        } == {
        app_to_nginx_mongodb = "${output.security_group_ids.app}->${output.security_group_ids.nginx}:tcp:27017-27017"
        nginx_to_mongodb     = "${output.security_group_ids.nginx}->${output.security_group_ids.mongodb}:tcp:27017-27017"
      } &&
      {
        for name, rule in aws_vpc_security_group_egress_rule.internal : name =>
        "${rule.security_group_id}->${rule.referenced_security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
        } == {
        for name, rule in aws_vpc_security_group_ingress_rule.internal : name =>
        "${rule.referenced_security_group_id}->${rule.security_group_id}:${rule.ip_protocol}:${rule.from_port}-${rule.to_port}"
      }
    )
    error_message = "The log store must add only 27017 from the app to Nginx and from Nginx to MongoDB, on both endpoints."
  }
}

run "common_security_with_one_replica" {
  module {
    source = "../modules/common"
  }

  variables {
    name            = "aiops"
    vpc_id          = "vpc-0123456789abcdef0"
    redis_enabled   = true
    mongodb_enabled = true
    data_replicas   = ["redis"]
  }

  assert {
    condition = toset(output.internal_connections) == toset([
      "alb_to_app", "app_to_pgbouncer", "app_to_postgres", "app_to_redis", "pgbouncer_to_postgres", "redis_to_redis",
    ])
    error_message = "A replica must open only the connections of its own tier."
  }
}

run "reject_unknown_replica_tier" {
  command = plan

  module {
    source = "../modules/common"
  }

  variables {
    name          = "aiops"
    vpc_id        = "vpc-0123456789abcdef0"
    data_replicas = ["postgresql"]
  }

  expect_failures = [var.data_replicas]
}
