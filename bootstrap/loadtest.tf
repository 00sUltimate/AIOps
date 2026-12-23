# Keep releases across environment teardown and Bastion replacement.
variable "loadtest_bucket_name" {
  type    = string
  default = null
  validation {
    condition     = var.loadtest_bucket_name == null || can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.loadtest_bucket_name))
    error_message = "Use a dedicated, globally unique S3 bucket name without dots."
  }
}

variable "loadtest_create_provider" {
  type     = bool
  default  = false
  nullable = false
}

resource "aws_s3_bucket" "loadtest" {
  count  = var.loadtest_bucket_name == null ? 0 : 1
  bucket = var.loadtest_bucket_name
  lifecycle {
    precondition {
      condition     = var.loadtest_bucket_name != var.state_bucket_name
      error_message = "Never use the state bucket for k6 releases."
    }
  }
}

resource "aws_s3_bucket_public_access_block" "loadtest" {
  count                   = length(aws_s3_bucket.loadtest)
  bucket                  = aws_s3_bucket.loadtest[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "loadtest" {
  count  = length(aws_s3_bucket.loadtest)
  bucket = aws_s3_bucket.loadtest[0].id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_iam_role" "loadtest_publish" {
  count = length(aws_s3_bucket.loadtest)
  name  = "aiops-loadtest-publish"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = local.provider_arn }
      Condition = {
        StringEquals = {
          "${local.issuer}:aud" = "sts.amazonaws.com"
          "${local.issuer}:sub" = "repo:00sUltimate@366810753/AIOps-LoadTest@1507913001:ref:refs/heads/main"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "loadtest_publish" {
  count = length(aws_s3_bucket.loadtest)
  name  = "publish-k6-bundle"
  role  = aws_iam_role.loadtest_publish[0].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "s3:PutObject"
      Resource = "arn:aws:s3:::${var.loadtest_bucket_name}/k6/current.tar.gz"
    }]
  })
}

output "loadtest_publish_role_arn" {
  value = one(aws_iam_role.loadtest_publish[*].arn)
}
