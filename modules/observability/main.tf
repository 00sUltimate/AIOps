locals {
  enabled              = var.images != null
  alertmanager_enabled = local.enabled && var.alertmanager_webhook_url != null && var.alertmanager_webhook_secret != null

  # 메모리 상한의 합 (1408 MiB) 은 t3.small 의 2 GiB 에서 OS 와 Docker 몫을 남긴다. tmpfs 는 이미지가 읽기 전용 루트에서 쓰는 경로다.
  container_options = merge(
    {
      prometheus = join(" ", [
        "--publish 9090:9090 --memory 640m",
        "--tmpfs /run/prometheus:uid=65534,gid=65534,mode=0700",
        "--mount type=bind,src=/srv/monitoring/prometheus,dst=/prometheus",
        # 파일 단위 마운트는 rename 으로 교체한 대상 파일을 따라가지 못한다.
        "--mount type=bind,src=/etc/monitoring/targets,dst=/etc/prometheus/targets,readonly",
      ])
      grafana = join(" ", concat([
        "--publish ${var.grafana_root_url == null ? "127.0.0.1:" : ""}3000:3000 --memory 640m",
        "--tmpfs /tmp",
        "--mount type=bind,src=/srv/monitoring/grafana,dst=/var/lib/grafana",
        "--mount type=bind,src=/opt/aiops-monitoring/grafana-admin-password,dst=/run/secrets/grafana-admin-password,readonly",
        "--env GF_SECURITY_ADMIN_PASSWORD__FILE=/run/secrets/grafana-admin-password",
        "--env GF_ANALYTICS_REPORTING_ENABLED=false",
        ], var.grafana_root_url == null ? [] : [
        "--env GF_SERVER_ROOT_URL=${var.grafana_root_url}",
        "--env GF_SECURITY_COOKIE_SECURE=true",
        # 공개하면 /metrics 가 로그인 없이 보인다.
        "--env GF_METRICS_ENABLED=false",
      ]))
    },
    local.alertmanager_enabled ? {
      alertmanager = join(" ", [
        "--publish 127.0.0.1:9093:9093 --memory 128m",
        "--tmpfs /run/alertmanager:uid=65534,gid=65534,mode=0700",
        "--mount type=bind,src=/srv/monitoring/alertmanager,dst=/alertmanager",
        "--env-file /run/aiops-monitoring/alertmanager.env",
      ])
    } : {}
  )
}

data "aws_ssm_parameter" "al2023" {
  count = local.enabled ? 1 : 0

  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

data "aws_ecr_repository" "this" {
  for_each = local.enabled ? var.images : {}

  name = "tripadvisor/${each.key}"
}

# 게시되지 않은 다이제스트는 plan에서 실패시킨다.
data "aws_ecr_image" "this" {
  for_each = local.enabled ? var.images : {}

  repository_name = data.aws_ecr_repository.this[each.key].name
  image_digest    = each.value
}

data "aws_secretsmanager_secret" "webhook" {
  count = local.alertmanager_enabled ? 1 : 0

  name = var.alertmanager_webhook_secret.name
}

# 인스턴스와 따로 둬서 호스트가 교체돼도 사설 IP가 남는다.
resource "aws_network_interface" "monitoring" {
  count = local.enabled ? 1 : 0

  subnet_id       = var.app_subnet_id
  security_groups = [var.security_group_id]

  tags = merge(var.tags, { Name = "${var.name}-monitoring" })
}

resource "aws_instance" "monitoring" {
  count = local.enabled ? 1 : 0

  ami                  = data.aws_ssm_parameter.al2023[0].value
  instance_type        = "t3.small"
  iam_instance_profile = aws_iam_instance_profile.monitoring[0].name
  user_data = replace(templatefile("${path.module}/bootstrap.sh.tftpl", {
    region   = var.region
    registry = split("/", data.aws_ecr_repository.this["prometheus"].repository_url)[0]
    containers = {
      for name, options in local.container_options : name => {
        options = options
        image   = "${data.aws_ecr_repository.this[name].repository_url}@${data.aws_ecr_image.this[name].image_digest}"
      }
    }
    webhook_secret_arn = one(data.aws_secretsmanager_secret.webhook[*].arn)
    cadvisor           = { for name, exporter in var.cadvisor : name => "${exporter.options} ${exporter.image} ${exporter.args}" }
    env_file           = file("${path.module}/../container_host/env_file.py")
    discover_targets   = file("${path.module}/discover_targets.py")
    discovery_args     = concat([var.vpc_id], var.was_service == null ? [] : [var.was_service.cluster, var.was_service.service])
    alertmanager_config = jsonencode({
      environment = { AIOPS_WEBHOOK_URL = var.alertmanager_webhook_url }
      secret_env  = { AIOPS_WEBHOOK_TOKEN = try(var.alertmanager_webhook_secret.key, null) }
    })
  }), "\r\n", "\n")
  user_data_replace_on_change = true

  network_interface {
    device_index          = 0
    network_interface_id  = aws_network_interface.monitoring[0].id
    delete_on_termination = false
  }

  # AL2023 AMI의 기본값 2는 브리지 네트워크의 컨테이너가 인스턴스 역할을 쓰게 한다.
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 20
  }

  # 수집 대상 태그의 형식은 modules/container_host 와 같다.
  tags = merge(var.tags, { Name = "${var.name}-monitoring" }, length(var.cadvisor) == 0 ? {} : {
    MetricsRole    = "monitoring"
    MetricsTargets = join(" ", [for name, exporter in var.cadvisor : "${name}:${exporter.port}"])
  })

  depends_on = [aws_iam_role_policy_attachment.monitoring_ssm, aws_iam_role_policy.monitoring]

  lifecycle {
    # AMI 갱신마다 호스트가 교체돼 지표 데이터를 잃지 않게 한다.
    ignore_changes = [ami]
  }
}
