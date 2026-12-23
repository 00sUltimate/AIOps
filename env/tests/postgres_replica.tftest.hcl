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

# 사설 주소는 plan 시점에 미정이라 모듈 출력을 고정한다. 대기 노드 그룹의 빈 구성은 container_host 테스트가 확인한다.
override_module {
  target = module.storage
  outputs = {
    pgbouncer_endpoint      = { host = "10.42.32.10", port = 6432 }
    postgres_endpoint       = { host = "10.42.32.20", port = 5432 }
    postgres_data_volume_id = "vol-0123456789abcdef0"
  }
}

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
  storage_images = {
    postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  }
  redis_image_digest = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
  nginx_image_digest = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
  data_replicas      = ["postgres"]
}

run "no_replica_by_default" {
  command = plan

  variables {
    data_replicas = []
  }

  assert {
    condition     = length(module.postgres_replica) == 0 && length(local.data_replica_asg_names) == 0
    error_message = "Without data_replicas no replica node may be planned."
  }
}

run "was_reads_through_nginx" {
  command = plan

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
        DB_READ_URL   = "jdbc:postgresql://10.42.32.40:5433/tripadvisor"
        REDIS_HOST    = "10.42.32.40"
        REDIS_PORT    = "6379"
      }
    )
    error_message = "A PostgreSQL replica must add only DB_READ_URL on the Nginx read port to the WAS."
  }

  # 규칙의 양 끝과 포트는 modules/common 테스트가 확인한다.
  assert {
    condition = toset(module.common.internal_connections) == toset([
      "alb_to_app", "app_to_pgbouncer", "app_to_postgres", "app_to_redis", "pgbouncer_to_postgres",
      "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis",
      "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis",
      "app_to_nginx_postgres_read", "postgres_to_postgres",
    ])
    error_message = "A PostgreSQL replica must open only the Nginx read port and the replication connection."
  }
}

run "nginx_prefers_the_replica" {
  command = plan

  override_module {
    target  = module.postgres_replica
    outputs = { stable_ip = "10.42.32.60", private_ip = "10.42.32.99", asg_name = "aiops-host-postgres-replica" }
  }

  assert {
    condition = (
      module.nginx[0].wiring.environment == tomap({
        PGBOUNCER_UPSTREAM        = "10.42.32.10:6432"
        POSTGRES_UPSTREAM         = "10.42.32.20:5432"
        POSTGRES_REPLICA_UPSTREAM = "10.42.32.60:5432"
        REDIS_UPSTREAM            = "10.42.32.30:6379"
      }) &&
      module.nginx[0].wiring.ready_command == "for port in 6432 5432 6379 5433; do (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null || return 1; done"
    )
    error_message = "Nginx must get the fixed address of the replica and be ready only once the read port listens."
  }
}

run "replica_host_wiring" {
  command = plan

  variables {
    data_secret_name = "aiops/data-other"
    storage_exporter_images = {
      node      = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      postgres  = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      pgbouncer = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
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
        nginx     = "sg-00000000000000006"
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
      module.postgres_replica[0].asg_name == "aiops-host-postgres-replica" &&
      module.postgres_replica[0].wiring.image_repository == "tripadvisor/postgres" &&
      module.postgres_replica[0].wiring.image_digest == var.storage_images.postgres &&
      module.postgres_replica[0].wiring.instance_type == "t3.micro" &&
      module.postgres_replica[0].wiring.subnet_id == "subnet-00000000000000005" &&
      module.postgres_replica[0].wiring.security_group_ids == toset(["sg-00000000000000004"]) &&
      module.postgres_replica[0].wiring.ready_command == "docker exec postgres-replica true"
    )
    error_message = "The replica must be a standby group running the image of the primary beside it, ready without waiting for the base backup."
  }

  assert {
    condition = (
      module.postgres_replica[0].wiring.environment == tomap({
        PG_ROLE          = "replica"
        PRIMARY_HOST     = "10.42.32.20"
        REPLICATION_USER = "replicator"
      }) &&
      module.postgres_replica[0].wiring.secret_name == "aiops/data-other" &&
      module.postgres_replica[0].wiring.secret_env == tomap({
        REPLICATION_PASSWORD = "PG_REPLICATION_PASSWORD"
        MONITOR_DB_PASSWORD  = "PG_MONITOR_PASSWORD"
      })
    )
    error_message = "The replica must copy the primary with the replication account from the data secret."
  }

  assert {
    condition = jsonencode(module.postgres_replica[0].wiring.exporters) == jsonencode({
      node = {
        image   = "prom/node-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111"
        port    = 9100
        options = "--pid host --volume /:/host:ro,rslave"
        args    = "--path.rootfs=/host"
        env     = {}
      }
      postgres = {
        image   = "quay.io/prometheuscommunity/postgres-exporter@sha256:2222222222222222222222222222222222222222222222222222222222222222"
        port    = 9187
        options = "--env DATA_SOURCE_URI=127.0.0.1:5432/postgres?sslmode=disable --env DATA_SOURCE_USER=pgmonitor"
        args    = ""
        env     = { DATA_SOURCE_PASS = "MONITOR_DB_PASSWORD" }
      }
    })
    error_message = "The replica must run the node and PostgreSQL exporters of the primary with the monitoring account only."
  }

  # 모듈이 대기 노드 설정을 출력하지 않아 소스로 단언한다.
  assert {
    condition = (
      length(module.postgres_replica) == 1 &&
      can(regex("\\n\\s*standby\\s*=\\s*\\{ metrics_role = \"postgres\", root_volume_size_gib = var\\.postgres_data_volume_size_gib \\+ 10 \\}\\n", file("postgres_replica.tf")))
    )
    error_message = "The replica must report as postgres and its root disk must hold the data of the primary."
  }
}

run "replica_without_exporters" {
  command = plan

  variables {
    storage_exporter_images = { node = null }
  }

  assert {
    condition     = length(module.postgres_replica[0].wiring.exporters) == 0
    error_message = "A null or missing digest must skip the exporter on the replica."
  }
}

run "core_scales_only_the_replica" {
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
        AIOPS_ASG_NAMES         = "aiops-host-postgres-replica"
        AIOPS_POSTGRES_ASG_NAME = "aiops-host-postgres-replica"
      }
    )
    error_message = "The core must allow the replica group and know it belongs to PostgreSQL."
  }

  # 문장을 통째로 비교해 액션이나 리소스가 넓어지면 실패하게 한다.
  assert {
    condition = (
      [for statement in jsondecode(aws_iam_role_policy.core_actions[0].policy).Statement : jsonencode(statement)] == [
        jsonencode({ Effect = "Allow", Action = "elasticloadbalancing:DescribeTargetHealth", Resource = "*" }),
        jsonencode({
          Effect   = "Allow"
          Action   = ["ecs:DescribeServices", "ecs:UpdateService"]
          Resource = "arn:aws:ecs:ap-northeast-2:123456789012:service/aiops-was/aiops-was"
        }),
        jsonencode({ Effect = "Allow", Action = "ecs:StopTask", Resource = "arn:aws:ecs:ap-northeast-2:123456789012:task/aiops-was/*" }),
        jsonencode({
          Effect    = "Allow"
          Action    = "ecs:ListTasks"
          Resource  = "*"
          Condition = { ArnEquals = { "ecs:cluster" = "arn:aws:ecs:ap-northeast-2:123456789012:cluster/aiops-was" } }
        }),
        jsonencode({ Effect = "Allow", Action = "autoscaling:DescribeAutoScalingGroups", Resource = "*" }),
        jsonencode({
          Effect   = "Allow"
          Action   = "autoscaling:SetDesiredCapacity"
          Resource = ["arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:*:autoScalingGroupName/aiops-host-postgres-replica"]
        }),
      ]
    )
    error_message = "Beyond the WAS the core may only change the desired capacity of the replica group."
  }
}

run "reject_replica_without_storage" {
  command = plan

  variables {
    storage_images = null
  }

  # Nginx도 primary를 요구하고, 그 검증이 먼저 실패하면 data_replicas의 검증은 돌지 않는다.
  expect_failures = [var.nginx_image_digest]
}

run "reject_replica_without_nginx" {
  command = plan

  variables {
    nginx_image_digest = null
  }

  expect_failures = [var.data_replicas]
}

run "reject_unwired_replica" {
  command = plan

  variables {
    data_replicas = ["postgres", "mongodb"]
  }

  expect_failures = [var.data_replicas]
}

run "reject_unknown_replica" {
  command = plan

  variables {
    data_replicas = ["postgresql"]
  }

  expect_failures = [var.data_replicas]
}
