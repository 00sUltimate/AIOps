variable "aws_account_id" {
  type        = string
  description = "AWS account ID allowed to deploy this environment"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be the 12-digit AWS project account ID."
  }
}

variable "region" {
  type        = string
  description = "AWS region where the infrastructure resources are deployed"
  default     = "ap-northeast-2"
}

variable "name" {
  type        = string
  description = "Name prefix for all resources"
  default     = "aiops"
}

variable "tags" {
  type        = map(string)
  description = "Default tags applied to all resources"
  default     = {}
}

variable "network_vpc_cidr" {
  type        = string
  description = "IPv4 /16 CIDR for the project VPC"
  default     = "10.42.0.0/16"
  nullable    = false
}

variable "network_availability_zone_ids" {
  type        = set(string)
  description = "Two regional Availability Zone IDs, or null to select automatically"
  default     = null
}

variable "app_port" {
  type        = number
  description = "TCP port shared by the application and the ALB target group"
  default     = 8080
  nullable    = false
}

variable "app_image_tag" {
  type        = string
  description = "Temporary image tag used only when was_release is null. Keep this null for reviewed releases."
  default     = null
}

variable "storage_images" {
  type = object({
    postgres  = string
    pgbouncer = string
  })
  description = "ECR digests of tripadvisor/postgres and tripadvisor/pgbouncer. Null skips data host and volume creation."
  default     = null
}

variable "storage_exporter_images" {
  type        = map(string)
  description = "Public image digests of the storage metric exporters keyed by node, postgres and pgbouncer. A missing or null digest skips that exporter."
  default     = {}
  nullable    = false
}

variable "storage_boot_generation" {
  type        = number
  description = "Raise to replace both storage hosts after a failed boot. The PostgreSQL data volume is kept."
  default     = 0
  nullable    = false

  validation {
    condition     = var.storage_boot_generation >= 0 && floor(var.storage_boot_generation) == var.storage_boot_generation
    error_message = "storage_boot_generation must be a non-negative integer."
  }
}

variable "redis_image_digest" {
  type        = string
  description = "ECR digest of tripadvisor/redis. Null skips the Redis host, its security group and the WAS Redis settings."
  default     = null

  validation {
    condition     = var.redis_image_digest == null ? true : can(regex("^sha256:[0-9a-f]{64}$", var.redis_image_digest))
    error_message = "redis_image_digest must be a SHA-256 digest such as sha256:<64 hex>."
  }
}

variable "data_secret_name" {
  type        = string
  description = "Data tier Secrets Manager JSON secret: REDIS_PASSWORD for the Redis host, PG_REPLICATION_PASSWORD and PG_MONITOR_PASSWORD for the storage hosts, MONGO_* for the MongoDB host (MONGO_LOG_* only with was_log_store_enabled)"
  default     = "aiops/data"
  nullable    = false
}

variable "redis_boot_generation" {
  type        = number
  description = "Raise to replace the Redis host after a failed boot. The cache starts empty."
  default     = 0
  nullable    = false

  validation {
    condition     = var.redis_boot_generation >= 0 && floor(var.redis_boot_generation) == var.redis_boot_generation
    error_message = "redis_boot_generation must be a non-negative integer."
  }
}

variable "nginx_image_digest" {
  type        = string
  description = "ECR digest of tripadvisor/nginx. Null skips the Nginx host and the WAS connects to the data hosts directly. Needs storage_images and redis_image_digest."
  default     = null

  validation {
    condition     = var.nginx_image_digest == null ? true : can(regex("^sha256:[0-9a-f]{64}$", var.nginx_image_digest))
    error_message = "nginx_image_digest must be a SHA-256 digest such as sha256:<64 hex>."
  }

  validation {
    condition     = var.nginx_image_digest == null || (var.storage_images != null && var.redis_image_digest != null)
    error_message = "nginx_image_digest needs both storage_images and redis_image_digest, because Nginx does not start without all three upstreams."
  }
}

variable "nginx_exclusive" {
  type        = bool
  description = "Remove the direct WAS rules to PgBouncer, PostgreSQL and Redis. Set it only after the WAS is stable through Nginx, because an ECS rollback returns to the direct addresses."
  default     = false
  nullable    = false

  validation {
    condition     = !var.nginx_exclusive || var.nginx_image_digest != null
    error_message = "nginx_exclusive needs nginx_image_digest. To remove Nginx, apply nginx_exclusive = false first."
  }
}

variable "nginx_boot_generation" {
  type        = number
  description = "Raise to replace the Nginx host after a failed boot. The WAS loses the data tier until it moves to the new address."
  default     = 0
  nullable    = false

  validation {
    condition     = var.nginx_boot_generation >= 0 && floor(var.nginx_boot_generation) == var.nginx_boot_generation
    error_message = "nginx_boot_generation must be a non-negative integer."
  }
}

variable "data_replicas" {
  type        = set(string)
  description = "Data tiers that get a standby replica node (0 to 1, starting at 0). Each tier adds its replication rule and the core permission to scale that node. postgres also adds the Nginx read port 5433 and the WAS DB_READ_URL, and needs storage_images and nginx_image_digest. redis needs redis_image_digest and mongodb needs mongodb_image_digest; neither serves reads."
  default     = []
  nullable    = false

  validation {
    condition     = length(setsubtract(var.data_replicas, ["postgres", "redis", "mongodb"])) == 0
    error_message = "data_replicas only accepts postgres, redis and mongodb."
  }

  validation {
    condition     = !contains(var.data_replicas, "postgres") || (var.storage_images != null && var.nginx_image_digest != null)
    error_message = "The postgres replica needs both storage_images and nginx_image_digest, because it copies the primary and is read only through Nginx."
  }

  validation {
    condition     = !contains(var.data_replicas, "redis") || var.redis_image_digest != null
    error_message = "The redis replica needs redis_image_digest, because it runs the image of the primary and copies it."
  }

  validation {
    condition     = !contains(var.data_replicas, "mongodb") || var.mongodb_image_digest != null
    error_message = "The mongodb replica needs mongodb_image_digest, because it runs the image of the primary and joins its replica set."
  }
}

variable "mongodb_image_digest" {
  type        = string
  description = "ECR digest of tripadvisor/mongodb. Null skips the MongoDB host, its data volume and its security group. Returning to null deletes the volume after a snapshot."
  default     = null

  validation {
    condition     = var.mongodb_image_digest == null ? true : can(regex("^sha256:[0-9a-f]{64}$", var.mongodb_image_digest))
    error_message = "mongodb_image_digest must be a SHA-256 digest such as sha256:<64 hex>."
  }
}

variable "mongodb_data_volume_size_gib" {
  type        = number
  description = "Size of the persistent MongoDB data volume in GiB"
  default     = 20
  nullable    = false
}

variable "mongodb_boot_generation" {
  type        = number
  description = "Raise to replace the MongoDB host after a failed boot or to apply changed account passwords. The data volume is kept."
  default     = 0
  nullable    = false

  validation {
    condition     = var.mongodb_boot_generation >= 0 && floor(var.mongodb_boot_generation) == var.mongodb_boot_generation
    error_message = "mongodb_boot_generation must be a non-negative integer."
  }
}

variable "was_log_store_enabled" {
  type        = bool
  description = "Open the WAS log path to MongoDB through Nginx 27017 and create the insert-only log account from MONGO_LOG_USER and MONGO_LOG_PASSWORD in data_secret_name. Needs nginx_image_digest and mongodb_image_digest. Changing it replaces the MongoDB and Nginx hosts, and the WAS loses the data tier until it moves to the new Nginx address."
  default     = false
  nullable    = false

  validation {
    condition     = !var.was_log_store_enabled || (var.nginx_image_digest != null && var.mongodb_image_digest != null)
    error_message = "was_log_store_enabled needs both nginx_image_digest and mongodb_image_digest, because the WAS reaches MongoDB only through Nginx."
  }
}

variable "was_log_store_capped_bytes" {
  type        = number
  description = "Size limit of the capped app_logs collection in bytes. The oldest logs are dropped beyond it. At least 1 MiB and, with was_log_store_enabled, at most half of mongodb_data_volume_size_gib. Changing it replaces the MongoDB host while was_log_store_enabled is true."
  default     = 5368709120
  nullable    = false

  validation {
    condition     = var.was_log_store_capped_bytes >= 1048576 && floor(var.was_log_store_capped_bytes) == var.was_log_store_capped_bytes
    error_message = "was_log_store_capped_bytes must be an integer of at least 1048576 (1 MiB)."
  }

  # 끈 상태에서는 보지 않는다. 작은 볼륨을 쓰는 기존 배포가 기본값 때문에 막히지 않게 한다.
  validation {
    condition     = !var.was_log_store_enabled || var.was_log_store_capped_bytes <= var.mongodb_data_volume_size_gib * pow(1024, 3) / 2
    error_message = "was_log_store_capped_bytes must be at most half of mongodb_data_volume_size_gib, to leave room for the indexes and the core data."
  }
}

variable "fluentd_image_digest" {
  type        = string
  description = "ECR digest of tripadvisor/fluentd, run as a log forwarder sidecar in reviewed WAS releases. It writes the WAS logs to MongoDB. Needs was_log_store_enabled, and MONGO_LOG_USER and MONGO_LOG_PASSWORD in was_secret_name. Null keeps the WAS logs only on the host, in size-limited json-file. Changing it rolls the WAS tasks."
  default     = null

  validation {
    condition     = var.fluentd_image_digest == null ? true : can(regex("^sha256:[0-9a-f]{64}$", var.fluentd_image_digest))
    error_message = "fluentd_image_digest must be a SHA-256 digest such as sha256:<64 hex>."
  }

  validation {
    condition     = var.fluentd_image_digest == null || var.was_log_store_enabled
    error_message = "fluentd_image_digest needs was_log_store_enabled = true, because the forwarder writes through that path."
  }
}

variable "host_exporter_images" {
  type        = map(string)
  description = "Public image digests of the Redis, Nginx and MongoDB host metric exporters keyed by node, redis, nginx and mongodb. A missing or null digest skips that exporter. Changing one replaces the hosts that run it."
  default     = {}
  nullable    = false

  # object 타입은 모르는 키를 조용히 버리므로 map으로 받아 거부한다.
  validation {
    condition     = length(setsubtract(keys(var.host_exporter_images), ["node", "redis", "nginx", "mongodb"])) == 0
    error_message = "host_exporter_images only accepts the keys node, redis, nginx and mongodb."
  }

  validation {
    condition = alltrue([
      for digest in values(var.host_exporter_images) : digest == null ? true : can(regex("^sha256:[0-9a-f]{64}$", digest))
    ])
    error_message = "Host exporter images must be SHA-256 digests such as sha256:<64 hex>."
  }
}

variable "cadvisor_image_digest" {
  type        = string
  description = "Public image digest of gcr.io/cadvisor/cadvisor, run on every Docker EC2 host (data tiers, replicas, Nginx, core and monitoring). Null runs no cAdvisor. Changing it replaces those hosts."
  default     = null

  validation {
    condition     = var.cadvisor_image_digest == null ? true : can(regex("^sha256:[0-9a-f]{64}$", var.cadvisor_image_digest))
    error_message = "cadvisor_image_digest must be a SHA-256 digest such as sha256:<64 hex>."
  }
}

variable "postgres_data_volume_size_gib" {
  type        = number
  description = "Size of the persistent PostgreSQL data volume in GiB"
  default     = 20
  nullable    = false
}

variable "observability_images" {
  type = object({
    prometheus   = string
    alertmanager = string
    grafana      = string
  })
  description = "ECR digests of tripadvisor/prometheus, tripadvisor/alertmanager and tripadvisor/grafana. Null skips the monitoring host and its security group. Changing one replaces the host and its local metrics."
  default     = null

  validation {
    condition = var.observability_images == null ? true : alltrue([
      for digest in values(var.observability_images) : can(regex("^sha256:[0-9a-f]{64}$", digest))
    ])
    error_message = "observability_images must be SHA-256 digests such as sha256:<64 hex>."
  }
}

variable "alertmanager_webhook_url" {
  type        = string
  description = "Webhook URL that receives alerts. It is written into the user data, so never put a secret in it. Alertmanager runs only with both this and alertmanager_webhook_secret. Leave both null with core_image_digest."
  default     = null

  validation {
    condition     = var.alertmanager_webhook_url == null ? true : can(regex("^https?://[^[:space:]]+$", var.alertmanager_webhook_url))
    error_message = "alertmanager_webhook_url must be an http(s) URL without whitespace."
  }
}

variable "alertmanager_webhook_secret" {
  type = object({
    name = string
    key  = string
  })
  description = "Name of the Secrets Manager JSON secret holding the webhook bearer token, and the key of the token in it"
  default     = null

  validation {
    condition = var.alertmanager_webhook_secret == null ? true : (
      can(regex("^[a-zA-Z0-9/_+=.@-]{1,512}$", var.alertmanager_webhook_secret.name)) &&
      can(regex("^[A-Za-z_][A-Za-z0-9_]*$", var.alertmanager_webhook_secret.key))
    )
    error_message = "alertmanager_webhook_secret needs a Secrets Manager secret name and a shell-style key name."
  }
}

variable "existing_ecr_repository_name" {
  type        = string
  description = "Existing same-account ECR repository to read. Null keeps the managed repository."
  default     = null
}

variable "app_health_path" {
  type        = string
  description = "HTTP path for application health checks"
  default     = "/health"
  nullable    = false

  validation {
    condition     = length(var.app_health_path) <= 1024 && can(regex("^/[A-Za-z0-9_./-]*$", var.app_health_path))
    error_message = "Use an absolute path such as /health or /healthz."
  }
}

variable "was_secret_name" {
  description = "Name of the existing Secrets Manager JSON secret containing the WAS startup settings"
  type        = string
  default     = "aiops/was"
  nullable    = false
}

variable "was_db_name" {
  description = "PostgreSQL database in the WAS DB_URL built from the Terraform-managed PgBouncer endpoint"
  type        = string
  default     = "tripadvisor"
  nullable    = false

  validation {
    condition     = can(regex("^[A-Za-z_][A-Za-z0-9_]{0,62}$", var.was_db_name))
    error_message = "was_db_name must be a PostgreSQL identifier of letters, digits and underscores."
  }
}

variable "was_https_enabled" {
  description = "Publish jihodoo.shop through the ALB for reviewed WAS releases by default. Set false for HTTP health checks only."
  type        = bool
  default     = null
}

variable "was_release" {
  type = object({
    tag    = string
    digest = string
  })
  description = "Backend commit tag and expected ECR digest, reviewed together in Git."
  default     = null

  validation {
    condition = var.was_release == null ? true : (
      can(regex("^([0-9a-f]{40}|[0-9a-f]{64})$", var.was_release.tag)) &&
      can(regex("^sha256:[0-9a-f]{64}$", var.was_release.digest))
    )
    error_message = "A release needs a full commit tag and an expected SHA-256 digest."
  }
}

variable "web_bucket_name" {
  type        = string
  description = "Existing S3 bucket holding the web bundle. Null skips the CloudFront web distribution."
  default     = null

  validation {
    condition     = var.web_bucket_name == null ? true : can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.web_bucket_name))
    error_message = "web_bucket_name must be a valid S3 bucket name."
  }
}

variable "web_domain" {
  type        = string
  description = "Public web domain served by CloudFront. A us-east-1 ACM certificate covering it must exist."
  default     = "www.jihodoo.shop"
  nullable    = false
}

variable "web_certificate_domain" {
  type        = string
  description = "Primary domain of the us-east-1 ACM certificate for web_domain. A wildcard certificate whose primary domain is the zone apex is fine if web_domain is covered."
  default     = "jihodoo.shop"
  nullable    = false
}

variable "web_zone_name" {
  type        = string
  description = "Public Route 53 hosted zone that contains web_domain"
  default     = "jihodoo.shop"
  nullable    = false
}

variable "web_api_origin_domain" {
  type        = string
  description = "HTTPS domain that CloudFront forwards /api/* to. It must match the deployed WAS domain."
  default     = "api.jihodoo.shop"
  nullable    = false
}

variable "core_image_digest" {
  type        = string
  description = "ECR digest of tripadvisor/infcore. Null skips the core host, its permissions and its security group. Setting it also points Alertmanager at the core. Needs observability_images and mongodb_image_digest."
  default     = null

  validation {
    condition     = var.core_image_digest == null ? true : can(regex("^sha256:[0-9a-f]{64}$", var.core_image_digest))
    error_message = "core_image_digest must be a SHA-256 digest such as sha256:<64 hex>."
  }

  validation {
    condition     = var.core_image_digest == null || (var.observability_images != null && var.mongodb_image_digest != null)
    error_message = "core_image_digest needs both observability_images and mongodb_image_digest, because the core reads Prometheus and does not start without MongoDB."
  }

  validation {
    condition     = var.core_image_digest == null || (var.alertmanager_webhook_url == null && var.alertmanager_webhook_secret == null)
    error_message = "core_image_digest sets the Alertmanager webhook itself. Leave alertmanager_webhook_url and alertmanager_webhook_secret null."
  }
}

variable "core_secret_name" {
  type        = string
  description = "Secrets Manager JSON secret of the core: AIOPS_CONSOLE_PASSWORD, AIOPS_WEBHOOK_TOKEN, MONGO_CORE_USER, MONGO_CORE_PASSWORD, and AIOPS_LLM_API_KEY with core_llm. Alertmanager reads the webhook token from it too."
  default     = "aiops/core"
  nullable    = false
}

variable "core_mode" {
  type        = string
  description = "OFF ignores alerts, DRY_RUN only records decisions, AUTO also changes the WAS service and the replica node count"
  default     = "DRY_RUN"
  nullable    = false

  validation {
    condition     = contains(["OFF", "DRY_RUN", "AUTO"], var.core_mode)
    error_message = "core_mode must be OFF, DRY_RUN or AUTO."
  }
}

variable "core_llm" {
  type = object({
    base_url = string
    model    = string
  })
  description = "OpenAI-compatible gateway on port 80 or 443 and its model. Both are written into the user data. The API key is AIOPS_LLM_API_KEY in core_secret_name. Null records every decision as NO_ACTION."
  default     = null

  # 빈 값이거나 보안 그룹이 막는 포트면 배포는 성공하고 모든 판단이 NO_ACTION이 된다. 계정 정보는 user data에 평문으로 남는다.
  validation {
    condition = var.core_llm == null ? true : (
      can(regex("^https?://[A-Za-z0-9.-]+(:(80|443))?(/[^[:space:]]*)?$", var.core_llm.base_url)) && can(regex("^[^[:space:]]+$", var.core_llm.model))
    )
    error_message = "core_llm needs an http(s) base_url on port 80 or 443 without credentials, and a model name, both without whitespace."
  }
}

variable "public_consoles_enabled" {
  type        = bool
  description = "Publish grafana, prometheus and core subdomains of jihodoo.shop through the public ALB. Prometheus has no login, so anyone can read every metric and the internal addresses. Changing it replaces the monitoring host and its local metrics and Grafana password."
  default     = false
  nullable    = false

  validation {
    condition     = !var.public_consoles_enabled || (var.core_image_digest != null && var.was_release != null && coalesce(var.was_https_enabled, true))
    error_message = "public_consoles_enabled needs core_image_digest and was_release, with was_https_enabled not false, because the consoles share the HTTPS listener of the WAS."
  }
}

variable "core_boot_generation" {
  type        = number
  description = "Raise to replace the core host after a failed boot or to apply changed secret values. The private address is kept."
  default     = 0
  nullable    = false

  validation {
    condition     = var.core_boot_generation >= 0 && floor(var.core_boot_generation) == var.core_boot_generation
    error_message = "core_boot_generation must be a non-negative integer."
  }
}
