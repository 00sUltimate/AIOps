locals {
  deploy_app     = var.app_image_tag != null
  reviewed_was   = local.deploy_app && var.expected_image_digest != null
  https          = local.reviewed_was && var.was_https_enabled
  domain         = "jihodoo.shop"
  use_existing   = var.existing_ecr_repository_name != null
  repository_url = local.use_existing ? data.aws_ecr_repository.existing[0].repository_url : aws_ecr_repository.app[0].repository_url
}

moved {
  from = aws_ecr_repository.app
  to   = aws_ecr_repository.app[0]
}

resource "aws_ecr_repository" "app" {
  count = local.use_existing ? 0 : 1

  name                 = "${var.name}-was"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = merge(var.tags, { Name = "${var.name}-was" })

  lifecycle {
    prevent_destroy = true
  }
}

data "aws_ecr_repository" "existing" {
  count = local.use_existing ? 1 : 0
  name  = var.existing_ecr_repository_name
}

data "aws_ecr_image" "app" {
  count = local.deploy_app ? 1 : 0

  repository_name = local.use_existing ? data.aws_ecr_repository.existing[0].name : aws_ecr_repository.app[0].name
  image_tag       = var.app_image_tag

  lifecycle {
    precondition {
      condition     = var.expected_image_digest == null || var.existing_ecr_repository_name == "tripadvisor/was-api"
      error_message = "Reviewed WAS releases must use tripadvisor/was-api."
    }
    precondition {
      condition     = !local.reviewed_was || (var.app_port == 8080 && var.app_health_path == "/healthz")
      error_message = "TripAdvisor requires the application port 8080 and /healthz."
    }
    postcondition {
      condition     = var.expected_image_digest == null || self.image_digest == var.expected_image_digest
      error_message = "The ECR tag changed or the release digest is wrong. Review the image before deployment."
    }
  }
}
