locals {
  # 배포 계정 정책이 aiops-host-* 이름만 PassRole 하도록 허용한다.
  host_name = "aiops-host-${var.name}"
  # 대기 노드는 primary와 이름이 달라도 같은 역할로 수집된다.
  metrics_role = var.standby == null ? var.name : var.standby.metrics_role
  # 대기 노드는 0대일 때도 주소가 정해져 있어야 하므로 항상 인터페이스를 따로 둔다.
  separate_interface = var.stable_address || var.standby != null
  bootstrap = {
    name            = var.name
    metrics_role    = local.metrics_role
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
    MetricsRole    = local.metrics_role
    MetricsTargets = join(" ", [for name, exporter in var.exporters : "${name}:${exporter.port}"])
  }
  host_tags = merge(var.tags, { Name = local.host_name }, local.metrics_tags)
  user_data = replace(templatefile("${path.module}/bootstrap.sh.tftpl", merge(local.bootstrap, {
    volume_serial = replace(join("", aws_ebs_volume.data[*].id), "-", "")
  })), "\r\n", "\n")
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

# 인터페이스와 그룹의 AZ가 어긋나면 노드를 처음 늘릴 때에야 실패하므로 서브넷에서 읽는다.
data "aws_subnet" "standby" {
  count = var.standby == null ? 0 : 1
  id    = var.subnet_id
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
  count = local.separate_interface ? 1 : 0

  subnet_id       = var.subnet_id
  security_groups = [var.security_group_id]

  tags = merge(var.tags, { Name = local.host_name })
}

resource "aws_instance" "this" {
  count = var.standby == null ? 1 : 0

  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = var.instance_type
  subnet_id                   = var.stable_address ? null : var.subnet_id
  associate_public_ip_address = var.stable_address ? null : false
  vpc_security_group_ids      = var.stable_address ? null : [var.security_group_id]
  iam_instance_profile        = aws_iam_instance_profile.this.name
  user_data                   = local.user_data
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

  tags = local.host_tags

  depends_on = [aws_iam_role_policy.this]

  lifecycle {
    # AMI 갱신마다 호스트가 교체되지 않게 한다.
    ignore_changes = [ami]
  }
}

# count를 붙이기 전에 만든 호스트가 교체되지 않게 한다.
moved {
  from = aws_instance.this
  to   = aws_instance.this[0]
}

resource "aws_launch_template" "this" {
  count = var.standby == null ? 0 : 1

  name_prefix   = "${local.host_name}-"
  image_id      = data.aws_ssm_parameter.al2023.value
  instance_type = var.instance_type
  user_data     = base64encode(local.user_data)

  iam_instance_profile {
    name = aws_iam_instance_profile.this.name
  }

  # 요청 종류를 비우면 ASG가 요구하는 일회성 요청이고, 중단되면 종료되며 최고가는 온디맨드 가격이다.
  instance_market_options {
    market_type = "spot"
  }

  # 서브넷 · 보안 그룹은 인터페이스가 정한다.
  network_interfaces {
    device_index          = 0
    network_interface_id  = aws_network_interface.this[0].id
    delete_on_termination = false
  }

  metadata_options {
    http_tokens = "required"
  }

  block_device_mappings {
    # Amazon Linux 2023 AMI의 루트 장치 이름이다. 다르면 루트가 아닌 빈 볼륨이 하나 더 붙는다.
    device_name = "/dev/xvda"

    ebs {
      encrypted             = true
      volume_type           = "gp3"
      volume_size           = var.standby.root_volume_size_gib
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = local.host_tags
  }

  tags = merge(var.tags, { Name = local.host_name })

  lifecycle {
    # AMI 갱신마다 계획에 변경이 뜨고 노드가 교체되지 않게 한다.
    ignore_changes = [image_id]
  }
}

resource "aws_autoscaling_group" "this" {
  count = var.standby == null ? 0 : 1

  name             = local.host_name
  min_size         = 0
  max_size         = 1
  desired_capacity = 0
  # 기존 인터페이스를 쓰는 launch template은 서브넷 대신 AZ 하나를 줘야 한다.
  availability_zones = [data.aws_subnet.standby[0].availability_zone]

  launch_template {
    id      = aws_launch_template.this[0].id
    version = aws_launch_template.this[0].latest_version
  }

  # 한 대뿐이라 교체 중 0대가 되는 것을 허용한다. 종료와 시작의 순서는 보장되지 않아,
  # 옛 노드가 인터페이스를 놓기 전의 시작은 실패할 수 있고 그룹의 재시도에 맡긴다 (실제 AWS에서는 미확인).
  instance_refresh {
    strategy = "Rolling"

    preferences {
      min_healthy_percentage = 0
    }
  }

  depends_on = [aws_iam_role_policy.this]

  lifecycle {
    # 노드 수는 Terraform 밖에서 조절한다.
    ignore_changes = [desired_capacity]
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
  instance_id                    = aws_instance.this[0].id
  stop_instance_before_detaching = true
}

# 호스트가 콘솔에 READY를 남길 때까지 apply를 붙잡아 소비자가 준비된 컨테이너에만 연결되게 한다.
# 대기 노드는 0대로 시작하므로 기다릴 대상이 없다.
resource "terraform_data" "ready" {
  count = var.standby == null ? 1 : 0

  triggers_replace = aws_instance.this[0].id

  provisioner "local-exec" {
    command = "bash ${path.module}/../storage/wait-ready.sh"
    environment = {
      REGION = var.region
      HOSTS  = "${var.name}=${aws_instance.this[0].id}"
    }
  }

  # 데이터 볼륨을 쓰는 호스트는 볼륨이 붙은 뒤에야 준비될 수 있다.
  depends_on = [aws_volume_attachment.data]
}

moved {
  from = terraform_data.ready
  to   = terraform_data.ready[0]
}
