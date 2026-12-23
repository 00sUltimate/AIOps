locals {
  enabled = var.images != null
  repositories = local.enabled ? {
    postgres  = "tripadvisor/postgres"
    pgbouncer = "tripadvisor/pgbouncer"
  } : {}
  images = {
    for role, repository in data.aws_ecr_repository.storage :
    role => "${repository.repository_url}@${data.aws_ecr_image.storage[role].image_digest}"
  }
  # DockerSource의 exporters · node-exporter compose 조각과 같은 이미지 · 옵션을 쓴다.
  exporter_catalog = {
    node = {
      roles   = ["postgres", "pgbouncer"]
      port    = 9100
      options = "--pid host --volume /:/host:ro,rslave"
      image   = "prom/node-exporter"
      args    = " --path.rootfs=/host"
    }
    postgres = {
      roles   = ["postgres"]
      port    = 9187
      options = "--env-file /run/aiops-storage/postgres-exporter.env --env DATA_SOURCE_URI=127.0.0.1:5432/postgres?sslmode=disable"
      image   = "quay.io/prometheuscommunity/postgres-exporter"
      args    = ""
    }
    pgbouncer = {
      roles   = ["pgbouncer"]
      port    = 9127
      options = "--env-file /run/aiops-storage/pgbouncer-exporter.env --env PGBOUNCER_EXPORTER_CONNECTION_STRING=postgres://pgstats@127.0.0.1:6432/pgbouncer?sslmode=disable"
      image   = "quay.io/prometheuscommunity/pgbouncer-exporter"
      args    = ""
    }
  }
  exporters = {
    for role in ["postgres", "pgbouncer"] : role => merge({
      for name, exporter in local.exporter_catalog :
      name => "${exporter.options} ${exporter.image}@${var.exporter_images[name]}${exporter.args}"
      if contains(exporter.roles, role) && lookup(var.exporter_images, name, null) != null
      }, {
      for name, exporter in var.cadvisor : name => "${exporter.options} ${exporter.image} ${exporter.args}"
    })
  }
  # 모니터링 호스트가 이 태그로 수집 대상을 찾는다. 형식은 modules/container_host 와 같다.
  metrics_tags = {
    for role, exporters in local.exporters : role => length(exporters) == 0 ? {} : {
      MetricsRole    = role
      MetricsTargets = join(" ", [for name in keys(exporters) : "${name}:${merge(local.exporter_catalog, var.cadvisor)[name].port}"])
    }
  }
  bootstrap = {
    region          = var.region
    secret_arn      = one(data.aws_secretsmanager_secret.was[*].arn)
    data_secret_arn = one(data.aws_secretsmanager_secret.data[*].arn)
    db_name         = var.db_name
    registry        = local.enabled ? split("/", data.aws_ecr_repository.storage["postgres"].repository_url)[0] : null
    credentials     = file("${path.module}/credentials.py")
    boot_generation = var.boot_generation
  }
}

data "aws_ssm_parameter" "al2023" {
  count = local.enabled ? 1 : 0

  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

data "aws_ecr_repository" "storage" {
  for_each = local.repositories

  name = each.value
}

# 게시되지 않은 다이제스트는 plan에서 실패시킨다.
data "aws_ecr_image" "storage" {
  for_each = local.repositories

  repository_name = data.aws_ecr_repository.storage[each.key].name
  image_digest    = var.images[each.key]
}

data "aws_secretsmanager_secret" "was" {
  count = local.enabled ? 1 : 0

  name = var.was_secret_name
}

data "aws_secretsmanager_secret" "data" {
  count = local.enabled ? 1 : 0

  name = var.data_secret_name
}

resource "aws_instance" "postgres" {
  count = local.enabled ? 1 : 0

  ami                         = data.aws_ssm_parameter.al2023[0].value
  instance_type               = "t3.micro"
  subnet_id                   = var.data_subnet_id
  associate_public_ip_address = false
  vpc_security_group_ids      = [var.postgres_security_group_id]
  iam_instance_profile        = aws_iam_instance_profile.storage[0].name
  user_data = replace(templatefile("${path.module}/bootstrap.sh.tftpl", merge(local.bootstrap, {
    role          = "postgres"
    image         = local.images["postgres"]
    volume_serial = replace(aws_ebs_volume.postgres_data[0].id, "-", "")
    postgres_host = ""
    exporters     = local.exporters["postgres"]
  })), "\r\n", "\n")
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = merge(var.tags, { Name = "${var.name}-postgres" }, local.metrics_tags["postgres"])

  depends_on = [aws_iam_role_policy.storage]

  lifecycle {
    # AMI 갱신마다 DB 호스트가 교체되지 않게 한다.
    ignore_changes = [ami]
  }
}

resource "aws_instance" "pgbouncer" {
  count = local.enabled ? 1 : 0

  ami                         = data.aws_ssm_parameter.al2023[0].value
  instance_type               = "t3.micro"
  subnet_id                   = var.data_subnet_id
  associate_public_ip_address = false
  vpc_security_group_ids      = [var.pgbouncer_security_group_id]
  iam_instance_profile        = aws_iam_instance_profile.storage[0].name
  user_data = replace(templatefile("${path.module}/bootstrap.sh.tftpl", merge(local.bootstrap, {
    role          = "pgbouncer"
    image         = local.images["pgbouncer"]
    volume_serial = ""
    postgres_host = aws_instance.postgres[0].private_ip
    exporters     = local.exporters["pgbouncer"]
  })), "\r\n", "\n")
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = merge(var.tags, { Name = "${var.name}-pgbouncer" }, local.metrics_tags["pgbouncer"])

  depends_on = [aws_iam_role_policy.storage]

  lifecycle {
    ignore_changes = [ami]
  }
}

# 각 호스트가 콘솔에 READY를 남길 때까지 apply를 붙잡아 WAS가 준비된 DB에만 연결되게 한다.
# 호스트별로 나눠 교체된 호스트의 새 인스턴스만 다시 기다린다.
resource "terraform_data" "ready" {
  for_each = local.enabled ? tomap({
    postgres  = aws_instance.postgres[0].id
    pgbouncer = aws_instance.pgbouncer[0].id
  }) : {}

  triggers_replace = each.value

  provisioner "local-exec" {
    command = "bash ${path.module}/wait-ready.sh"
    environment = {
      REGION = var.region
      HOSTS  = "${each.key}=${each.value}"
    }
  }

  # PostgreSQL은 볼륨이 붙은 뒤에야 준비될 수 있다.
  depends_on = [aws_volume_attachment.postgres_data]
}
