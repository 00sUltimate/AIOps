mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_ecr_repository" {
    defaults = {
      arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/redis"
      repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/redis"
    }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef" }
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
  observability_enabled         = false
}

run "redis_disabled_by_default" {
  command = plan

  assert {
    condition = (
      length(module.redis) == 0 && output.redis == null &&
      !contains(keys(output.common.security_group_ids), "redis")
    )
    error_message = "Without a Redis digest no Redis host, gate or security group may be planned."
  }
}

# 사설 주소는 plan 시점에 미정이라 WAS 컨테이너 값은 modules/compute 테스트, 규칙은 modules/common 테스트가 확인한다.
run "redis_from_digest" {
  command = plan

  variables {
    redis_image_digest = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
  }

  assert {
    condition = (
      length(module.redis) == 1 && output.redis.port == 6379 &&
      contains(keys(output.common.security_group_ids), "redis")
    )
    error_message = "A Redis digest must plan the Redis host behind its gate together with the Redis security group."
  }
}

run "reject_redis_image_tag" {
  command = plan

  variables {
    redis_image_digest = "latest"
  }

  expect_failures = [var.redis_image_digest]
}
