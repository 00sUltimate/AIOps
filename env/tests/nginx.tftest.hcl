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

# 사설 주소와 보안 그룹 ID는 plan 시점에 미정이라 모듈 출력을 고정해 WAS 컨테이너와 Nginx 호스트까지의 배선을 확인한다.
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
  observability_enabled         = false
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
}

run "direct_paths_without_nginx" {
  command = plan

  assert {
    condition = (
      module.compute.was_environment == {
        SERVER_PORT   = "8080"
        DB_URL        = "jdbc:postgresql://10.42.32.10:6432/tripadvisor"
        DB_DIRECT_URL = "jdbc:postgresql://10.42.32.20:5432/tripadvisor"
        REDIS_HOST    = "10.42.32.30"
        REDIS_PORT    = "6379"
      }
    )
    error_message = "Without an Nginx digest the WAS must keep connecting to PgBouncer, PostgreSQL and Redis directly."
  }

  assert {
    condition = (
      length(module.nginx) == 0 && output.nginx == null &&
      toset(keys(output.common.security_group_ids)) == toset(["alb", "app", "pgbouncer", "postgres", "redis"]) &&
      toset(module.common.internal_connections) == toset(["alb_to_app", "app_to_pgbouncer", "app_to_postgres", "app_to_redis", "pgbouncer_to_postgres"])
    )
    error_message = "Without an Nginx digest no Nginx host, security group or rule may be planned."
  }
}

run "was_moves_to_nginx_and_keeps_direct_rules" {
  command = plan

  variables {
    nginx_image_digest = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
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
    error_message = "With Nginx, DB_URL, DB_DIRECT_URL and REDIS_HOST must all use the Nginx address on unchanged ports."
  }

  # 규칙의 양 끝과 포트는 modules/common 테스트가 확인한다.
  assert {
    condition = (
      output.nginx == "10.42.32.40" && contains(keys(output.common.security_group_ids), "nginx") &&
      toset(module.common.internal_connections) == toset([
        "alb_to_app", "app_to_pgbouncer", "app_to_postgres", "app_to_redis", "pgbouncer_to_postgres",
        "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis",
        "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis",
      ])
    )
    error_message = "An Nginx digest alone must open the Nginx path and keep the direct app rules for an ECS rollback."
  }
}

run "exclusive_nginx_removes_direct_rules" {
  command = plan

  variables {
    nginx_image_digest = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
    nginx_exclusive    = true
  }

  override_module {
    target  = module.nginx
    outputs = { private_ip = "10.42.32.40" }
  }

  assert {
    condition = toset(module.common.internal_connections) == toset([
      "alb_to_app", "pgbouncer_to_postgres",
      "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis",
      "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis",
    ])
    error_message = "nginx_exclusive must reach the shared security groups and leave the app only the Nginx path."
  }
}

run "nginx_host_wiring" {
  command = plan

  variables {
    nginx_image_digest    = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
    nginx_boot_generation = 2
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
      # app 서브넷은 app_placement에만 둔다. 다른 출력에서 읽으면 삭제 때 NAT 경로가 먼저 지워질 수 있어 plan이 실패해야 한다.
      primary           = { data_subnet_id = "subnet-00000000000000005" }
      scale_out         = {}
      app_placement     = { primary_subnet_id = "subnet-00000000000000003", scale_out_subnet_id = "subnet-00000000000000004" }
      storage_placement = { data_subnet_id = "subnet-00000000000000005", data_subnet_availability_zone = "ap-northeast-2a" }
    }
  }

  assert {
    condition = (
      module.nginx[0].wiring.image_repository == "tripadvisor/nginx" &&
      module.nginx[0].wiring.image_digest == var.nginx_image_digest &&
      module.nginx[0].wiring.subnet_id == "subnet-00000000000000005" &&
      module.nginx[0].wiring.security_group_ids == toset(["sg-00000000000000006"]) &&
      module.nginx[0].wiring.environment == tomap({
        PGBOUNCER_UPSTREAM = "10.42.32.10:6432"
        POSTGRES_UPSTREAM  = "10.42.32.20:5432"
        REDIS_UPSTREAM     = "10.42.32.30:6379"
      }) &&
      module.nginx[0].wiring.boot_generation == 2 &&
      module.nginx[0].wiring.ready_command == "for port in 6432 5432 6379; do (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null || return 1; done"
    )
    error_message = "The Nginx host must run its own image in the data subnet with its own security group and boot generation, the three data hosts as upstreams and a check of all three ports."
  }
}

run "reject_nginx_without_redis" {
  command = plan

  variables {
    nginx_image_digest = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
    redis_image_digest = null
  }

  expect_failures = [var.nginx_image_digest]
}

run "reject_nginx_without_storage" {
  command = plan

  variables {
    nginx_image_digest = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
    storage_images     = null
  }

  expect_failures = [var.nginx_image_digest]
}

run "reject_exclusive_without_nginx" {
  command = plan

  variables {
    nginx_exclusive = true
  }

  expect_failures = [var.nginx_exclusive]
}

run "reject_nginx_image_tag" {
  command = plan

  variables {
    nginx_image_digest = "latest"
  }

  expect_failures = [var.nginx_image_digest]
}
