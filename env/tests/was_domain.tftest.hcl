mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_region" {
    defaults = { name = "ap-northeast-2" }
  }
  mock_data "aws_acm_certificate" {
    defaults = { arn = "arn:aws:acm:ap-northeast-2:123456789012:certificate/01234567-89ab-cdef-0123-456789abcdef" }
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
  was_release = {
    tag    = "0123456789abcdef0123456789abcdef01234567"
    digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  }
}

run "publish_reviewed_release_by_default" {
  command = plan
  assert {
    condition     = output.compute.https_host == "jihodoo.shop"
    error_message = "The reviewed WAS release must publish the apex ALB alias by default."
  }
}

run "defer_dns_until_certificate_is_ready" {
  command = plan
  variables {
    was_https_enabled = false
  }
  assert {
    condition     = output.compute.https_host == null
    error_message = "The HTTP health-only override must skip the DNS alias."
  }
}

run "skip_dns_without_reviewed_release" {
  command = plan
  variables {
    was_release = null
  }
  assert {
    condition     = output.compute.https_host == null
    error_message = "An environment without a reviewed WAS release must not publish the domain."
  }
}
