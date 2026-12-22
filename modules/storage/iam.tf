# 배포 계정 정책이 aiops-* 이름만 허용하므로 name 접두사를 유지한다.
resource "aws_iam_role" "storage" {
  count = local.enabled ? 1 : 0

  name_prefix = "${var.name}-storage-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_instance_profile" "storage" {
  count = local.enabled ? 1 : 0

  name_prefix = "${var.name}-storage-"
  role        = aws_iam_role.storage[0].name
}

# 부팅 때 두 시크릿의 DB 계정을 읽고 두 이미지를 받는 데 필요한 권한만 준다.
resource "aws_iam_role_policy" "storage" {
  count = local.enabled ? 1 : 0

  name = "storage-bootstrap"
  role = aws_iam_role.storage[0].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = [data.aws_secretsmanager_secret.was[0].arn, data.aws_secretsmanager_secret.data[0].arn] },
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
        Resource = [for repository in data.aws_ecr_repository.storage : repository.arn]
      },
    ]
  })
}
