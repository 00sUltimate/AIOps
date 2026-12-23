mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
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
  redis_image_digest   = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
  nginx_image_digest   = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
  mongodb_image_digest = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
}

# 유닛 · 태그 · 비밀 전달의 렌더는 container_host 테스트가 확인하고, 여기서는 어느 호스트에 무엇을 넘기는지 확인한다.
run "no_host_exporters_by_default" {
  command = plan

  assert {
    condition = alltrue([
      for host in [module.redis[0], module.nginx[0], module.mongodb[0]] : length(host.wiring.exporters) == 0
    ])
    error_message = "Without digests no host may get an exporter."
  }
}

run "node_and_own_exporter_on_each_host" {
  command = plan

  variables {
    host_exporter_images = {
      node    = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      redis   = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      nginx   = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
      mongodb = "sha256:4444444444444444444444444444444444444444444444444444444444444444"
    }
  }

  # 타입이 다른 객체의 == 는 항상 거짓이라 JSON으로 비교한다.
  assert {
    condition = jsonencode(module.redis[0].wiring.exporters) == jsonencode({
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
    error_message = "The Redis host must run the node and Redis exporters with the Redis password."
  }

  assert {
    condition = jsonencode(module.nginx[0].wiring.exporters) == jsonencode({
      nginx = {
        image   = "nginx/nginx-prometheus-exporter@sha256:3333333333333333333333333333333333333333333333333333333333333333"
        port    = 9113
        options = ""
        args    = "--nginx.scrape-uri=http://127.0.0.1:8081/nginx_status"
        env     = {}
      }
      node = {
        image   = "prom/node-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111"
        port    = 9100
        options = "--pid host --volume /:/host:ro,rslave"
        args    = "--path.rootfs=/host"
        env     = {}
      }
    })
    error_message = "The Nginx host must run the node and Nginx exporters without any secret."
  }

  assert {
    condition = jsonencode(module.mongodb[0].wiring.exporters) == jsonencode({
      mongodb = {
        image   = "percona/mongodb_exporter@sha256:4444444444444444444444444444444444444444444444444444444444444444"
        port    = 9216
        options = "--env MONGODB_URI=mongodb://127.0.0.1:27017/admin?directConnection=true"
        args    = "--collector.diagnosticdata --collector.replicasetstatus"
        env     = { MONGODB_USER = "MONGO_MONITOR_USER", MONGODB_PASSWORD = "MONGO_MONITOR_PASSWORD" }
      }
      node = {
        image   = "prom/node-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111"
        port    = 9100
        options = "--pid host --volume /:/host:ro,rslave"
        args    = "--path.rootfs=/host"
        env     = {}
      }
    })
    error_message = "The MongoDB host must run the node and MongoDB exporters with the monitoring account only."
  }
}

run "null_digest_skips_one_exporter" {
  command = plan

  variables {
    host_exporter_images = { node = null, redis = "sha256:2222222222222222222222222222222222222222222222222222222222222222" }
  }

  assert {
    condition = (
      keys(module.redis[0].wiring.exporters) == tolist(["redis"]) &&
      length(module.nginx[0].wiring.exporters) == 0 && length(module.mongodb[0].wiring.exporters) == 0
    )
    error_message = "A null or missing digest must skip only that exporter."
  }
}

run "reject_host_exporter_image_tag" {
  command = plan

  variables {
    host_exporter_images = { redis = "v1.99.0" }
  }

  expect_failures = [var.host_exporter_images]
}

run "reject_unknown_host_exporter" {
  command = plan

  variables {
    host_exporter_images = { postgres = "sha256:2222222222222222222222222222222222222222222222222222222222222222" }
  }

  expect_failures = [var.host_exporter_images]
}

# 태그는 수집기의 이름과 포트로 만든다. Storage와 모니터링의 태그는 각 모듈 테스트가 확인한다.
run "cadvisor_on_every_docker_host" {
  command = plan

  variables {
    cadvisor_image_digest = "sha256:5555555555555555555555555555555555555555555555555555555555555555"
    data_replicas         = ["postgres", "redis", "mongodb"]
    observability_images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    core_image_digest = "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  }

  assert {
    condition = alltrue([
      for host in [
        module.redis[0], module.nginx[0], module.mongodb[0], module.core[0],
        module.postgres_replica[0], module.redis_replica[0], module.mongodb_replica[0],
      ] : host.wiring.exporters["cadvisor"].port == 9101
    ])
    error_message = "Every container host must run cAdvisor on 9101."
  }

  assert {
    condition     = module.storage.exporters == { postgres = ["cadvisor"], pgbouncer = ["cadvisor"] }
    error_message = "Both storage hosts must run cAdvisor."
  }
}
