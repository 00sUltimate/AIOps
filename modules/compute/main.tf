locals {
  deploy_app = var.app_image_tag != null
}

resource "aws_ecr_repository" "app" {
  name                 = "${var.name}-was"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = merge(var.tags, { Name = "${var.name}-was" })
}

data "aws_ecr_image" "app" {
  count = local.deploy_app ? 1 : 0

  repository_name = aws_ecr_repository.app.name
  image_tag       = var.app_image_tag
}
