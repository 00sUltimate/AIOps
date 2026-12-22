locals {
  # 배포 계정 정책이 aiops-host-* 이름만 PassRole 하도록 허용한다.
  host_name = "aiops-host-${var.name}"
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

data "aws_ecr_repository" "this" {
  name = var.image.repository
}

# 게시되지 않은 다이제스트는 plan에서 실패시킨다.
data "aws_ecr_image" "this" {
  repository_name = data.aws_ecr_repository.this.name
  image_digest    = var.image.digest
}

data "aws_secretsmanager_secret" "this" {
  count = var.secret_name == null ? 0 : 1
  name  = var.secret_name
}

resource "aws_iam_role" "this" {
  name = local.host_name
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
  tags = var.tags
}

resource "aws_iam_instance_profile" "this" {
  name = local.host_name
  role = aws_iam_role.this.name
  tags = var.tags
}

# 부팅 때 지정한 secret을 읽고 이미지 하나를 받는 데 필요한 권한만 준다.
resource "aws_iam_role_policy" "this" {
  name = "container-host-bootstrap"
  role = aws_iam_role.this.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      for secret in data.aws_secretsmanager_secret.this :
      { Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = secret.arn }
      ], [
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
        Resource = data.aws_ecr_repository.this.arn
      },
    ])
  })
}

resource "aws_instance" "this" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  associate_public_ip_address = false
  vpc_security_group_ids      = [var.security_group_id]
  iam_instance_profile        = aws_iam_instance_profile.this.name
  user_data = replace(templatefile("${path.module}/bootstrap.sh.tftpl", {
    name            = var.name
    region          = var.region
    secret_arn      = one(data.aws_secretsmanager_secret.this[*].arn)
    registry        = split("/", data.aws_ecr_repository.this.repository_url)[0]
    image           = "${data.aws_ecr_repository.this.repository_url}@${data.aws_ecr_image.this.image_digest}"
    env_file        = file("${path.module}/env_file.py")
    config          = jsonencode({ environment = var.environment, secret_env = var.secret_env })
    ready_command   = var.ready_command
    boot_generation = var.boot_generation
  }), "\r\n", "\n")
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = merge(var.tags, { Name = local.host_name })

  depends_on = [aws_iam_role_policy.this]

  lifecycle {
    # AMI 갱신마다 호스트가 교체되지 않게 한다.
    ignore_changes = [ami]
  }
}

# 호스트가 콘솔에 READY를 남길 때까지 apply를 붙잡아 소비자가 준비된 컨테이너에만 연결되게 한다.
resource "terraform_data" "ready" {
  triggers_replace = aws_instance.this.id

  provisioner "local-exec" {
    command = "bash ${path.module}/../storage/wait-ready.sh"
    environment = {
      REGION = var.region
      HOSTS  = "${var.name}=${aws_instance.this.id}"
    }
  }
}
