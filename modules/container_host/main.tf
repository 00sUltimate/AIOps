locals {
  # 배포 계정 정책이 aiops-host-* 이름만 PassRole 하도록 허용한다.
  host_name = "aiops-host-${var.name}"
  bootstrap = {
    name            = var.name
    region          = var.region
    secret_arn      = one(data.aws_secretsmanager_secret.this[*].arn)
    registry        = split("/", data.aws_ecr_repository.this.repository_url)[0]
    image           = "${data.aws_ecr_repository.this.repository_url}@${data.aws_ecr_image.this.image_digest}"
    env_file        = file("${path.module}/env_file.py")
    config          = jsonencode({ environment = var.environment, secret_env = merge(var.secret_env, { for key in values(var.secret_files) : key => key }) })
    secret_files    = var.secret_files
    data_path       = var.data_volume == null ? null : var.data_volume.container_path
    stop_timeout    = var.stop_timeout
    ready_command   = var.ready_command
    boot_generation = var.boot_generation
    exporters = {
      for name, exporter in var.exporters : name => {
        env = exporter.env
        run = join(" ", compact([
          length(exporter.env) > 0 ? "--env-file /run/aiops-host/${name}-exporter.env" : "",
          exporter.options, exporter.image, exporter.args,
        ]))
      }
    }
  }
  # 모니터링 호스트가 이 태그로 수집 대상을 찾는다. 형식은 modules/storage 와 같다.
  metrics_tags = length(var.exporters) == 0 ? {} : {
    MetricsRole    = var.name
    MetricsTargets = join(" ", [for name, exporter in var.exporters : "${name}:${exporter.port}"])
  }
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

# 인스턴스와 따로 둬서 호스트가 교체돼도 사설 IP가 남는다.
resource "aws_network_interface" "this" {
  count = var.stable_address ? 1 : 0

  subnet_id       = var.subnet_id
  security_groups = [var.security_group_id]

  tags = merge(var.tags, { Name = local.host_name })
}

resource "aws_instance" "this" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = var.instance_type
  subnet_id                   = var.stable_address ? null : var.subnet_id
  associate_public_ip_address = var.stable_address ? null : false
  vpc_security_group_ids      = var.stable_address ? null : [var.security_group_id]
  iam_instance_profile        = aws_iam_instance_profile.this.name
  user_data = replace(templatefile("${path.module}/bootstrap.sh.tftpl", merge(local.bootstrap, {
    volume_serial = replace(join("", aws_ebs_volume.data[*].id), "-", "")
  })), "\r\n", "\n")
  user_data_replace_on_change = true

  # 서브넷 · 보안 그룹은 인터페이스가 정하며 AWS가 위 세 인자와 함께 받지 않는다.
  dynamic "network_interface" {
    for_each = aws_network_interface.this

    content {
      device_index          = 0
      network_interface_id  = network_interface.value.id
      delete_on_termination = false
    }
  }

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = merge(var.tags, { Name = local.host_name }, local.metrics_tags)

  depends_on = [aws_iam_role_policy.this]

  lifecycle {
    # AMI 갱신마다 호스트가 교체되지 않게 한다.
    ignore_changes = [ami]
  }
}

# 호스트가 교체돼도 남고, 지울 때는 스냅샷을 만든다.
resource "aws_ebs_volume" "data" {
  count = var.data_volume == null ? 0 : 1

  availability_zone = var.data_volume.availability_zone
  type              = "gp3"
  size              = var.data_volume.size_gib
  encrypted         = true
  final_snapshot    = true

  tags = merge(var.tags, { Name = "${local.host_name}-data" })
}

resource "aws_volume_attachment" "data" {
  count = var.data_volume == null ? 0 : 1

  device_name                    = "/dev/sdf"
  volume_id                      = aws_ebs_volume.data[0].id
  instance_id                    = aws_instance.this.id
  stop_instance_before_detaching = true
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

  # 데이터 볼륨을 쓰는 호스트는 볼륨이 붙은 뒤에야 준비될 수 있다.
  depends_on = [aws_volume_attachment.data]
}
