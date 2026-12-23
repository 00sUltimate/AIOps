mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_region" {
    defaults = { name = "ap-northeast-2" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

# 사설 주소는 plan 시점에 미정이라 모듈 출력을 고정한다.
override_module {
  target  = module.redis
  outputs = { private_ip = "10.42.32.30" }
}

variables {
  aws_account_id                = "123456789012"
  network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
  existing_ecr_repository_name  = "tripadvisor/was-api"
  app_image_tag                 = null
  app_port                      = 8080
  app_health_path               = "/healthz"
  was_https_enabled             = false
  was_release = {
    tag    = "0123456789abcdef0123456789abcdef01234567"
    digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  }
  redis_image_digest = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
  data_replicas      = ["redis"]
}

run "no_redis_replica_without_opting_in" {
  command = plan

  variables {
    data_replicas = []
  }

  assert {
    condition = (
      length(module.redis_replica) == 0 && length(local.data_replica_asg_names) == 0 &&
      !contains(module.common.internal_connections, "redis_to_redis")
    )
    error_message = "Without redis in data_replicas no replica node or replication rule may be planned."
  }
}

run "replica_host_wiring" {
  command = plan

  variables {
    data_secret_name = "aiops/data-other"
    host_exporter_images = {
      node  = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      redis = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
    }
  }

  override_module {
    target = module.common
    outputs = {
      security_group_ids = {
        alb       = "sg-00000000000000001"
        app       = "sg-00000000000000002"
        pgbouncer = "sg-00000000000000003"
        postgres  = "sg-00000000000000004"
        redis     = "sg-00000000000000005"
      }
      app_instance_profile_name = "aiops-app-ssm"
      app_instance_role_name    = "aiops-app-ssm"
    }
  }

  override_module {
    target = module.network
    outputs = {
      data_route_table_id = "rtb-0123456789abcdef0"
      vpc_id              = "vpc-0123456789abcdef0"
      vpc_cidr            = "10.42.0.0/16"
      public_subnet_ids   = { apne2-az1 = "subnet-00000000000000001", apne2-az2 = "subnet-00000000000000002" }
      app_subnet_ids      = { apne2-az1 = "subnet-00000000000000003", apne2-az2 = "subnet-00000000000000004" }
      data_subnet_ids     = { apne2-az1 = "subnet-00000000000000005", apne2-az2 = "subnet-00000000000000006" }
      primary             = { app_subnet_id = "subnet-00000000000000003", data_subnet_id = "subnet-00000000000000005" }
      scale_out           = { app_subnet_id = "subnet-00000000000000004" }
      app_placement       = { primary_subnet_id = "subnet-00000000000000003", scale_out_subnet_id = "subnet-00000000000000004" }
      storage_placement   = { data_subnet_id = "subnet-00000000000000005", data_subnet_availability_zone = "ap-northeast-2a" }
    }
  }

  assert {
    condition = (
      module.redis_replica[0].asg_name == "aiops-host-redis-replica" &&
      module.redis_replica[0].wiring.image_repository == "tripadvisor/redis" &&
      module.redis_replica[0].wiring.image_digest == var.redis_image_digest &&
      module.redis_replica[0].wiring.instance_type == "t3.small" &&
      module.redis_replica[0].wiring.subnet_id == "subnet-00000000000000005" &&
      module.redis_replica[0].wiring.security_group_ids == toset(["sg-00000000000000005"]) &&
      module.redis_replica[0].wiring.ready_command == "docker exec redis-replica true"
    )
    error_message = "The replica must be a standby group running the image of the primary beside it, ready without waiting for the sync."
  }

  assert {
    condition = (
      module.redis_replica[0].wiring.environment == tomap({ REDIS_PRIMARY_HOST = "10.42.32.30" }) &&
      module.redis_replica[0].wiring.secret_name == "aiops/data-other" &&
      module.redis_replica[0].wiring.secret_env == tomap({ REDIS_PASSWORD = "REDIS_PASSWORD" })
    )
    error_message = "The replica must copy the Redis primary with the password of the data secret."
  }

  assert {
    condition = jsonencode(module.redis_replica[0].wiring.exporters) == jsonencode({
      node = {
        image   = "prom/node-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111"
        port    = 9100
        options = "--pid host --volume /:/host:ro,rslave"
        args    = "--path.rootfs=/host"
        env     = {}
      }
      redis = {
        image   = "oliver006/redis_exporter@sha256:2222222222222222222222222222222222222222222222222222222222222222"
        port    = 9121
        options = "--env REDIS_ADDR=redis://127.0.0.1:6379"
        args    = "--disable-scrape-endpoint"
        env     = { REDIS_PASSWORD = "REDIS_PASSWORD" }
      }
    })
    error_message = "The replica must run the node and Redis exporters of the primary."
  }

  # 모듈이 대기 노드 설정을 출력하지 않아 소스로 단언한다.
  assert {
    condition     = length(module.redis_replica) == 1 && can(regex("\\n\\s*standby\\s*=\\s*\\{ metrics_role = \"redis\" \\}\\n", file("redis_replica.tf")))
    error_message = "The replica must report as redis."
  }
}

# 앱은 Redis 주소를 하나만 받으므로 복제본은 Nginx와 WAS를 바꾸지 않는다. Nginx 출력을 고정하면 wiring이 비므로 run을 나눈다.
run "replica_leaves_nginx_alone" {
  command = plan

  variables {
    storage_images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    nginx_image_digest = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
  }

  override_module {
    target = module.storage
    outputs = {
      pgbouncer_endpoint      = { host = "10.42.32.10", port = 6432 }
      postgres_endpoint       = { host = "10.42.32.20", port = 5432 }
      postgres_data_volume_id = "vol-0123456789abcdef0"
    }
  }

  assert {
    condition = (
      module.nginx[0].wiring.environment == tomap({
        PGBOUNCER_UPSTREAM = "10.42.32.10:6432"
        POSTGRES_UPSTREAM  = "10.42.32.20:5432"
        REDIS_UPSTREAM     = "10.42.32.30:6379"
      }) &&
      module.nginx[0].wiring.ready_command == "for port in 6432 5432 6379; do (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null || return 1; done"
    )
    error_message = "A Redis replica must not change what Nginx receives."
  }

  # 규칙의 양 끝과 포트는 modules/common 테스트가 확인한다.
  assert {
    condition = toset(module.common.internal_connections) == toset([
      "alb_to_app", "app_to_pgbouncer", "app_to_postgres", "app_to_redis", "pgbouncer_to_postgres",
      "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis",
      "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis",
      "redis_to_redis",
    ])
    error_message = "A Redis replica must open only the replication connection."
  }
}

run "replica_leaves_the_was_alone" {
  command = plan

  variables {
    storage_images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    nginx_image_digest = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
  }

  override_module {
    target = module.storage
    outputs = {
      pgbouncer_endpoint      = { host = "10.42.32.10", port = 6432 }
      postgres_endpoint       = { host = "10.42.32.20", port = 5432 }
      postgres_data_volume_id = "vol-0123456789abcdef0"
    }
  }

  override_module {
    target  = module.nginx
    outputs = { private_ip = "10.42.32.40" }
  }

  assert {
    condition = (
      module.compute.was_environment == {
        SERVER_PORT   = "8080"
        DB_URL        = "jdbc:postgresql://10.42.32.40:6432/tripadvisor"
        DB_DIRECT_URL = "jdbc:postgresql://10.42.32.40:5432/tripadvisor"
        REDIS_HOST    = "10.42.32.40"
        REDIS_PORT    = "6379"
      }
    )
    error_message = "A Redis replica must not change what the WAS receives."
  }
}

run "core_scales_each_replica" {
  command = plan

  variables {
    data_replicas = ["postgres", "redis"]
    storage_images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    nginx_image_digest   = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
    mongodb_image_digest = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
    observability_images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    core_image_digest = "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  }

  override_module {
    target = module.storage
    outputs = {
      pgbouncer_endpoint      = { host = "10.42.32.10", port = 6432 }
      postgres_endpoint       = { host = "10.42.32.20", port = 5432 }
      postgres_data_volume_id = "vol-0123456789abcdef0"
    }
  }

  override_module {
    target  = module.mongodb
    outputs = { private_ip = "10.42.32.50", data_volume_id = "vol-0123456789abcdef0" }
  }

  override_module {
    target  = module.observability
    outputs = { private_ip = "10.42.16.20", instance_id = "i-0123456789abcdef0", alertmanager_enabled = true }
  }

  assert {
    condition = (
      { for key, value in module.core[0].wiring.environment : key => value if strcontains(key, "ASG") } == {
        AIOPS_ASG_NAMES         = "aiops-host-postgres-replica,aiops-host-redis-replica"
        AIOPS_POSTGRES_ASG_NAME = "aiops-host-postgres-replica"
        AIOPS_REDIS_ASG_NAME    = "aiops-host-redis-replica"
      }
    )
    error_message = "The core must allow both replica groups and know which tier each belongs to."
  }

  assert {
    condition = (
      [
        for statement in jsondecode(aws_iam_role_policy.core_actions[0].policy).Statement : jsonencode(statement)
        if strcontains(jsonencode(statement), "autoscaling")
        ] == [
        jsonencode({ Effect = "Allow", Action = "autoscaling:DescribeAutoScalingGroups", Resource = "*" }),
        jsonencode({
          Effect = "Allow"
          Action = "autoscaling:SetDesiredCapacity"
          Resource = [
            "arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:*:autoScalingGroupName/aiops-host-postgres-replica",
            "arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:*:autoScalingGroupName/aiops-host-redis-replica",
          ]
        }),
      ]
    )
    error_message = "The core may only change the desired capacity of the enabled replica groups."
  }
}

run "core_scales_the_redis_replica_alone" {
  command = plan

  variables {
    mongodb_image_digest = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
    observability_images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    core_image_digest = "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  }

  override_module {
    target  = module.mongodb
    outputs = { private_ip = "10.42.32.50", data_volume_id = "vol-0123456789abcdef0" }
  }

  override_module {
    target  = module.observability
    outputs = { private_ip = "10.42.16.20", instance_id = "i-0123456789abcdef0", alertmanager_enabled = true }
  }

  assert {
    condition = (
      { for key, value in module.core[0].wiring.environment : key => value if strcontains(key, "ASG") } == {
        AIOPS_ASG_NAMES      = "aiops-host-redis-replica"
        AIOPS_REDIS_ASG_NAME = "aiops-host-redis-replica"
      }
    )
    error_message = "With only a Redis replica the core must still receive its group."
  }

  assert {
    condition = (
      flatten([
        for statement in jsondecode(aws_iam_role_policy.core_actions[0].policy).Statement : statement.Resource
        if statement.Action == "autoscaling:SetDesiredCapacity"
      ]) == ["arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:*:autoScalingGroupName/aiops-host-redis-replica"]
    )
    error_message = "With only a Redis replica the core may only scale the Redis replica group."
  }
}

run "reject_replica_without_redis" {
  command = plan

  variables {
    redis_image_digest = null
  }

  expect_failures = [var.data_replicas]
}
