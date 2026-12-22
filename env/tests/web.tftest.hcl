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
  mock_data "aws_s3_bucket" {
    defaults = {
      id                          = "aiops-web-bundle"
      arn                         = "arn:aws:s3:::aiops-web-bundle"
      bucket_regional_domain_name = "aiops-web-bundle.s3.ap-northeast-2.amazonaws.com"
    }
  }
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z1234567890" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"

  mock_data "aws_acm_certificate" {
    defaults = { arn = "arn:aws:acm:us-east-1:123456789012:certificate/01234567-89ab-cdef-0123-456789abcdef" }
  }
}

# Known IDs at plan time let the OAC link and the bucket policy condition be checked.
override_resource {
  target = module.web[0].aws_cloudfront_origin_access_control.web
  values = { id = "E2OACTEST" }
}

override_resource {
  target = module.web[0].aws_cloudfront_function.spa
  values = { arn = "arn:aws:cloudfront::123456789012:function/aiops-web-spa" }
}

override_resource {
  target = module.web[0].aws_cloudfront_distribution.web
  values = {
    arn            = "arn:aws:cloudfront::123456789012:distribution/EDISTTEST"
    domain_name    = "d111111abcdef8.cloudfront.net"
    hosted_zone_id = "Z2FDTNDATAQYW2"
  }
}

variables {
  aws_account_id                = "123456789012"
  network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
  existing_ecr_repository_name  = "tripadvisor/was-api"
  was_release                   = null
  observability_enabled         = false
}

run "web_disabled_by_default" {
  command = plan
  assert {
    condition     = length(module.web) == 0 && output.web.distribution_id == null
    error_message = "Without a web bucket no CloudFront resource or lookup may be planned."
  }
}

run "web_enabled_with_bucket" {
  command = apply
  variables {
    web_bucket_name = "aiops-web-bundle"
  }

  assert {
    condition = (
      module.web[0].distribution.aliases == toset(["www.jihodoo.shop"]) &&
      module.web[0].distribution.default_root_object == "index.html" &&
      startswith(module.web[0].distribution.viewer_certificate[0].acm_certificate_arn, "arn:aws:acm:us-east-1:")
    )
    error_message = "The distribution must serve the web alias with the us-east-1 certificate."
  }

  assert {
    condition = (
      module.web[0].certificate_domain == "jihodoo.shop" &&
      module.web[0].distribution.aliases == toset(["www.jihodoo.shop"])
    )
    error_message = "The certificate must be looked up by its primary domain, not by the web alias."
  }

  assert {
    condition = (
      one(module.web[0].distribution.default_cache_behavior[0].function_association).event_type == "viewer-request"
    )
    error_message = "The default behavior must follow origin caching and rewrite SPA routes on viewer-request."
  }

  assert {
    condition = one([
      for o in module.web[0].distribution.origin : o.origin_access_control_id
      if o.origin_id == module.web[0].distribution.default_cache_behavior[0].target_origin_id
    ]) == module.web[0].origin_access_control_id
    error_message = "The S3 origin must sign requests with the OAC."
  }

  assert {
    condition = (
      module.web[0].distribution.ordered_cache_behavior[0].path_pattern == "/api/*" &&
      toset(module.web[0].distribution.ordered_cache_behavior[0].allowed_methods) == toset(["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]) &&
      length(module.web[0].distribution.ordered_cache_behavior[0].function_association) == 0 &&
      one([
        for o in module.web[0].distribution.origin : o.domain_name
        if o.origin_id == module.web[0].distribution.ordered_cache_behavior[0].target_origin_id
      ]) == "api.jihodoo.shop"
    )
    error_message = "/api/* must pass every method uncached to the API origin without the SPA function."
  }

  assert {
    condition = jsondecode(module.web[0].bucket_policy).Statement == [{
      Sid       = "AllowCloudFrontRead"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "arn:aws:s3:::aiops-web-bundle/*"
      Condition = {
        StringEquals = { "AWS:SourceArn" = "arn:aws:cloudfront::123456789012:distribution/EDISTTEST" }
      }
    }]
    error_message = "Only this distribution may read objects from the web bucket."
  }

  assert {
    condition     = module.web[0].dns_records == { A = "www.jihodoo.shop", AAAA = "www.jihodoo.shop" }
    error_message = "The web domain must get both A and AAAA aliases."
  }
}

# 세 도메인을 서로 다르게 주어 변수 배선이 섞이거나 상수로 박히면 잡는다.
run "web_domains_are_wired_independently" {
  command = apply
  variables {
    web_bucket_name        = "aiops-web-bundle"
    web_domain             = "www.example.com"
    web_certificate_domain = "example.com"
    web_zone_name          = "zone.test"
  }

  assert {
    condition = (
      module.web[0].certificate_domain == "example.com" &&
      module.web[0].distribution.aliases == toset(["www.example.com"])
    )
    error_message = "The certificate lookup must use web_certificate_domain and the alias must use web_domain."
  }
}
