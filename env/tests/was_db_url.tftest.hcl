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
}

# PgBouncer 주소는 plan 시점에 미정이라 컨테이너 값은 modules/compute 테스트가 확인한다.
run "plan_release_with_managed_pgbouncer" {
  command = plan
  variables {
    storage_images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
  }
  assert {
    condition     = output.storage.pgbouncer_endpoint.port == 6432
    error_message = "A reviewed release must plan together with the PgBouncer that supplies its DB_URL."
  }
}

run "wire_data_secret_and_exporters_into_storage" {
  command = plan
  variables {
    storage_images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    data_secret_name = "aiops/data-other"
    storage_exporter_images = {
      node      = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      pgbouncer = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
  }
  assert {
    condition = (
      module.storage.data_secret_name == "aiops/data-other" &&
      toset(module.storage.exporters["postgres"]) == toset(["node"]) &&
      toset(module.storage.exporters["pgbouncer"]) == toset(["node", "pgbouncer"])
    )
    error_message = "The data secret name and the exporter digests must reach the storage module."
  }
}

run "reject_invalid_db_name" {
  command = plan
  variables {
    was_db_name = "trip-advisor"
  }
  expect_failures = [var.was_db_name]
}

run "reject_fractional_storage_boot_generation" {
  command = plan
  variables {
    storage_boot_generation = 1.5
  }
  expect_failures = [var.storage_boot_generation]
}
