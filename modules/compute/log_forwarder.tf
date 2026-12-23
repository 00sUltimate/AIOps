data "aws_ecr_repository" "log_forwarder" {
  count = local.log_forwarder == null ? 0 : 1
  name  = "tripadvisor/fluentd"
}

# 게시되지 않은 다이제스트는 plan에서 실패시킨다.
data "aws_ecr_image" "log_forwarder" {
  count = local.log_forwarder == null ? 0 : 1

  repository_name = data.aws_ecr_repository.log_forwarder[0].name
  image_digest    = local.log_forwarder.image_digest
}

locals {
  log_forwarder = local.reviewed_was ? var.was_log_forwarder : null

  log_forwarder_containers = [for forwarder in local.log_forwarder[*] : {
    name      = "fluentd"
    image     = "${data.aws_ecr_repository.log_forwarder[0].repository_url}@${data.aws_ecr_image.log_forwarder[0].image_digest}"
    essential = false
    memory    = 160
    # ECS가 FireLens 컨테이너에 채우는 값이다. 적지 않으면 plan마다 작업 정의가 교체된다.
    user          = "0"
    restartPolicy = { enabled = true }
    firelensConfiguration = {
      type    = "fluentd"
      options = { config-file-type = "file", config-file-value = "/fluentd/etc/extra.conf" }
    }
    environment = [
      { name = "MONGO_LOG_HOST", value = forwarder.mongo_host },
      { name = "MONGO_LOG_PORT", value = "27017" },
      { name = "MONGO_LOG_DB", value = forwarder.mongo_db },
    ]
    secrets = [for key in ["MONGO_LOG_USER", "MONGO_LOG_PASSWORD"] : {
      name      = key
      valueFrom = "${data.aws_secretsmanager_secret.was[0].arn}:${key}::"
    }]
    logConfiguration = {
      logDriver = "json-file"
      options   = { max-size = "10m", max-file = "3" }
    }
  }]

  # 전달기는 Docker가 16 KiB마다 자른 줄을 합치지 못해 JSON이 깨진다. 스택을 줄이고, 잘려도 근본 원인이 남게 먼저 찍는다.
  log_forwarder_was_environment = local.log_forwarder == null ? [] : [
    { name = "LOGGING_STRUCTURED_FORMAT_CONSOLE", value = "logstash" },
    { name = "LOGGING_STRUCTURED_JSON_STACKTRACE_MAXLENGTH", value = "8192" },
    { name = "LOGGING_STRUCTURED_JSON_STACKTRACE_ROOT", value = "first" },
  ]
}
