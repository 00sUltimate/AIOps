data "aws_partition" "current" {
  count = local.enabled ? 1 : 0
}

data "aws_caller_identity" "current" {
  count = local.enabled ? 1 : 0
}

resource "aws_iam_role" "monitoring" {
  count = local.enabled ? 1 : 0

  name        = "${var.name}-monitoring-ssm"
  description = "Allows the monitoring host to register with Systems Manager"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "monitoring_ssm" {
  count = local.enabled ? 1 : 0

  role       = aws_iam_role.monitoring[0].name
  policy_arn = "arn:${data.aws_partition.current[0].partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "monitoring" {
  count = local.enabled ? 1 : 0

  name = "${var.name}-monitoring-ssm"
  role = aws_iam_role.monitoring[0].name
  tags = var.tags
}

# 부팅 때 실행할 이미지만 받고, Alertmanager 가 있을 때만 웹훅 토큰의 secret 하나를 읽는다. 나머지는 수집 대상 조회용이다.
resource "aws_iam_role_policy" "monitoring" {
  count = local.enabled ? 1 : 0

  name = "monitoring-bootstrap"
  role = aws_iam_role.monitoring[0].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      for secret in data.aws_secretsmanager_secret.webhook :
      { Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = secret.arn }
      ], [
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
        Resource = [for name in keys(local.container_options) : data.aws_ecr_repository.this[name].arn]
      },
      # DescribeInstances 는 리소스 수준 제한을 지원하지 않는다.
      { Effect = "Allow", Action = "ec2:DescribeInstances", Resource = "*" },
      ], [
      for service in var.was_service[*] : {
        Effect   = "Allow"
        Action   = ["ecs:ListTasks", "ecs:DescribeTasks"]
        Resource = "*"
        Condition = {
          ArnEquals = {
            "ecs:cluster" = "arn:${data.aws_partition.current[0].partition}:ecs:${var.region}:${data.aws_caller_identity.current[0].account_id}:cluster/${service.cluster}"
          }
        }
      }
    ])
  })
}
