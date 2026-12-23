mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

# 사설 주소는 plan 시점에 미정이라 모듈 출력을 고정한다.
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
  app_image_tag                 = null
  was_release                   = null
  existing_ecr_repository_name  = null
  storage_images = {
    postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  }
  redis_image_digest    = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
  nginx_image_digest    = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
  mongodb_image_digest  = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
  was_log_store_enabled = true
}

run "log_store_off_by_default" {
  command = plan

  variables {
    was_log_store_enabled = null
    # 기본 상한이 절반을 넘는 볼륨이다. 끈 상태에서는 막지 않아야 한다.
    mongodb_data_volume_size_gib = 8
  }

  assert {
    condition = (
      toset(module.common.internal_connections) == toset([
        "alb_to_app", "app_to_pgbouncer", "app_to_postgres", "app_to_redis", "pgbouncer_to_postgres",
        "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis",
        "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis",
      ]) &&
      module.nginx[0].wiring.environment == tomap({
        PGBOUNCER_UPSTREAM = "10.42.32.10:6432"
        POSTGRES_UPSTREAM  = "10.42.32.20:5432"
        REDIS_UPSTREAM     = "10.42.32.30:6379"
      }) &&
      module.nginx[0].wiring.ready_command == "for port in 6432 5432 6379; do (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null || return 1; done" &&
      module.mongodb[0].wiring.environment == tomap({ MONGO_REPLSET = "rs0", MONGO_CORE_DB = "aiops" }) &&
      module.mongodb[0].wiring.secret_env == tomap({
        for key in [
          "MONGO_INITDB_ROOT_USERNAME", "MONGO_INITDB_ROOT_PASSWORD", "MONGO_MONITOR_USER", "MONGO_MONITOR_PASSWORD",
          "MONGO_CORE_USER", "MONGO_CORE_PASSWORD",
        ] : key => key
      }) &&
      module.mongodb[0].wiring.ready_command == join(" && ", [
        "token=$(curl -fsS -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)",
        "ip=$(curl -fsS -H \"X-aws-ec2-metadata-token: $token\" http://169.254.169.254/latest/meta-data/local-ipv4)",
        "docker exec -e \"MONGO_RS_MEMBERS=$ip:27017\" mongodb rs-init.sh",
      ])
    )
    error_message = "Even with both images the log store must stay off: no rule, variable, secret key or readiness check may change."
  }
}

# environment는 user data에 평문으로, secret_env는 키 이름만 들어간다. 전체를 비교해 비밀번호가 평문 쪽으로 옮겨가면 실패한다.
run "mongodb_creates_the_log_account" {
  command = plan

  variables {
    data_replicas = ["mongodb"]
  }

  assert {
    condition = (
      module.mongodb[0].wiring.environment == tomap({
        MONGO_REPLSET          = "rs0"
        MONGO_CORE_DB          = "aiops"
        MONGO_LOG_CAPPED_BYTES = "5368709120"
      }) &&
      module.mongodb[0].wiring.secret_env == tomap({
        for key in [
          "MONGO_INITDB_ROOT_USERNAME", "MONGO_INITDB_ROOT_PASSWORD", "MONGO_MONITOR_USER", "MONGO_MONITOR_PASSWORD",
          "MONGO_CORE_USER", "MONGO_CORE_PASSWORD", "MONGO_LOG_USER", "MONGO_LOG_PASSWORD",
        ] : key => key
      })
    )
    error_message = "MongoDB must get the size limit as a plain integer and the log account only as names of secret keys."
  }

  assert {
    condition = module.mongodb[0].wiring.ready_command == join(" && ", [
      "docker exec mongodb grep -q MONGO_LOG_CAPPED_BYTES /usr/local/bin/rs-init.sh",
      "token=$(curl -fsS -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)",
      "ip=$(curl -fsS -H \"X-aws-ec2-metadata-token: $token\" http://169.254.169.254/latest/meta-data/local-ipv4)",
      "docker exec -e \"MONGO_RS_MEMBERS=$ip:27017\" mongodb rs-init.sh",
    ])
    error_message = "READY must fail on an image that ignores the log account, and still wait for rs-init.sh."
  }

  assert {
    condition     = !anytrue([for key in keys(module.mongodb_replica[0].wiring.secret_env) : startswith(key, "MONGO_LOG_")])
    error_message = "The replica must not receive the log account, because accounts arrive by replication."
  }
}

# 상한은 기본 볼륨(20GiB)의 정확히 절반이라 허용되는 가장 큰 값이다.
run "log_store_size_limit" {
  command = plan

  variables {
    was_log_store_capped_bytes = 10737418240
  }

  assert {
    condition     = module.mongodb[0].wiring.environment.MONGO_LOG_CAPPED_BYTES == "10737418240"
    error_message = "was_log_store_capped_bytes must reach the MongoDB host."
  }

  # nginx_exclusive는 앱의 직접 규칙을 지우므로, 끈 상태에서 봐야 app → mongodb 규칙이 없다는 것이 드러난다.
  assert {
    condition = toset(module.common.internal_connections) == toset([
      "alb_to_app", "app_to_pgbouncer", "app_to_postgres", "app_to_redis", "pgbouncer_to_postgres",
      "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis", "app_to_nginx_mongodb",
      "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis", "nginx_to_mongodb",
    ])
    error_message = "Without nginx_exclusive the log store must add only its two rules, never a direct one from the app to MongoDB."
  }
}

# 두 주소를 다르게 고정해 어느 출력을 쓰는지 구분한다.
run "nginx_forwards_to_mongodb" {
  command = plan

  variables {
    nginx_exclusive = true
  }

  override_module {
    target  = module.mongodb
    outputs = { private_ip = "10.42.32.50", stable_ip = "10.42.32.51", data_volume_id = "vol-0123456789abcdef0" }
  }

  assert {
    condition = (
      module.nginx[0].wiring.environment == tomap({
        PGBOUNCER_UPSTREAM = "10.42.32.10:6432"
        POSTGRES_UPSTREAM  = "10.42.32.20:5432"
        REDIS_UPSTREAM     = "10.42.32.30:6379"
        MONGODB_UPSTREAM   = "10.42.32.51:27017"
      }) &&
      module.nginx[0].wiring.ready_command == "for port in 6432 5432 6379 27017; do (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null || return 1; done"
    )
    error_message = "Nginx must forward to the MongoDB address that does not wait for its boot, and be ready only once it listens on 27017."
  }

  # 규칙의 양 끝과 포트는 modules/common 테스트가 확인한다.
  assert {
    condition = toset(module.common.internal_connections) == toset([
      "alb_to_app", "pgbouncer_to_postgres",
      "app_to_nginx_pgbouncer", "app_to_nginx_postgres", "app_to_nginx_redis", "app_to_nginx_mongodb",
      "nginx_to_pgbouncer", "nginx_to_postgres", "nginx_to_redis", "nginx_to_mongodb",
    ])
    error_message = "The log path must survive nginx_exclusive without a direct rule from the app to MongoDB."
  }
}

# Nginx EC2가 MongoDB의 준비 게이트에 의존하면 그 local-exec가 실행돼 실패한다. Nginx 자신의 게이트는 대상에서 뺀다.
# 대상 밖의 출력은 미정이므로, Nginx가 쓰는 MongoDB 주소만 정해졌는지 본다.
run "nginx_does_not_wait_for_mongodb" {
  command = apply

  plan_options {
    target = [module.nginx[0].aws_instance.this]
  }

  override_resource {
    target = module.mongodb[0].aws_network_interface.this
    values = { private_ip = "10.42.32.50" }
  }

  assert {
    condition     = module.mongodb[0].stable_ip == "10.42.32.50"
    error_message = "The Nginx host must be created without waiting for MongoDB to boot."
  }
}

run "reject_log_store_without_nginx" {
  command = plan

  variables {
    nginx_image_digest = null
  }

  expect_failures = [var.was_log_store_enabled]
}

run "reject_log_store_without_mongodb" {
  command = plan

  variables {
    mongodb_image_digest = null
  }

  expect_failures = [var.was_log_store_enabled]
}

run "reject_log_forwarder_without_log_store" {
  command = plan

  variables {
    was_log_store_enabled = false
    fluentd_image_digest  = "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  }

  expect_failures = [var.fluentd_image_digest]
}

run "reject_log_store_below_1_mib" {
  command = plan

  variables {
    was_log_store_capped_bytes = 1048575
  }

  expect_failures = [var.was_log_store_capped_bytes]
}

run "reject_fractional_log_store_size" {
  command = plan

  variables {
    was_log_store_capped_bytes = 1048576.5
  }

  expect_failures = [var.was_log_store_capped_bytes]
}

run "reject_log_store_above_half_the_volume" {
  command = plan

  variables {
    was_log_store_capped_bytes = 10737418241
  }

  expect_failures = [var.was_log_store_capped_bytes]
}
