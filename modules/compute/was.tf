# Only the ARN and key names enter state. The ECS agent fetches values at task start.
data "aws_secretsmanager_secret" "was" {
  count = local.reviewed_was ? 1 : 0
  name  = var.was_secret_name
}

data "aws_region" "was" {
  count = local.reviewed_was ? 1 : 0

  lifecycle {
    postcondition {
      condition     = self.name == "ap-northeast-2"
      error_message = "The reviewed WAS release and its dependencies must be in Seoul."
    }
  }
}

resource "aws_cloudwatch_log_group" "was" {
  count = local.reviewed_was ? 1 : 0

  name              = "/ecs/${var.name}-was"
  retention_in_days = 7
  tags              = var.tags
}

resource "aws_iam_role" "was_execution" {
  count = local.reviewed_was ? 1 : 0

  name = "${var.name}-was-execution"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
  tags = var.tags
}

resource "aws_iam_role_policy" "was_execution" {
  count = local.reviewed_was ? 1 : 0

  name = "was-startup"
  role = aws_iam_role.was_execution[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = data.aws_secretsmanager_secret.was[0].arn
      },
      {
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:GetDownloadUrlForLayer", "ecr:BatchGetImage"]
        Resource = one(data.aws_ecr_repository.existing[*].arn)
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.was[0].arn}:*"
      }
      ], [
      for repository in data.aws_ecr_repository.log_forwarder : {
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:GetDownloadUrlForLayer", "ecr:BatchGetImage"]
        Resource = repository.arn
      }
    ])
  })
}

locals {
  # DB_URL comes from either the environment or the secret, never both.
  # REDIS_PASSWORD is listed only with Redis, since a missing key in the secret stops the task from starting.
  was_keys = concat(
    var.was_db_url == null ? ["DB_URL"] : [],
    ["DB_USERNAME", "DB_PASSWORD", "JWT_SECRET", "DATA_GO_KR_SERVICE_KEY"],
    var.was_redis_endpoint == null ? [] : ["REDIS_PASSWORD"]
  )
  was_startup = local.reviewed_was ? {
    secrets = [for key in local.was_keys : {
      name      = key
      valueFrom = "${data.aws_secretsmanager_secret.was[0].arn}:${key}::"
    }]
    logConfiguration = local.log_forwarder == null ? {
      logDriver = "awslogs"
      options = tomap({
        awslogs-group         = aws_cloudwatch_log_group.was[0].name
        awslogs-region        = data.aws_region.was[0].name
        awslogs-stream-prefix = "ecs"
      })
      } : {
      logDriver = "awsfirelens"
      # 전달기가 멈춘 동안 호스트의 Docker가 쌓아 둘 로그 건수다. 기본값(약 100만 건)은 호스트 메모리를 다 쓸 수 있다.
      options = tomap({ log-driver-buffer-limit = "10000" })
    }
  } : null
}
