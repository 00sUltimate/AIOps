variable "name" {
  type        = string
  description = "Name prefix for resources in this module"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to resources in this module"
  default     = {}
}

variable "vpc_id" {
  type        = string
  description = "VPC for the load balancer and ECS workers"
}

variable "public_subnet_ids" {
  type        = set(string)
  description = "Public subnets in both AZs for the ALB"
}

variable "primary_app_subnet_id" {
  type        = string
  description = "App subnet for the first-AZ ECS worker"
}

variable "scale_out_app_subnet_id" {
  type        = string
  description = "App subnet for the second-AZ ECS worker"
}

variable "alb_security_group_id" {
  type        = string
  description = "Common security group for the public ALB"
}

variable "app_security_group_id" {
  type        = string
  description = "Common security group attached to ECS task interfaces"
}

variable "app_instance_profile_name" {
  type        = string
  description = "Common IAM instance profile for app EC2 hosts"
}

variable "app_instance_role_name" {
  type        = string
  description = "Role in the app instance profile to grant ECS agent permissions"
}

variable "app_port" {
  type        = number
  description = "TCP port used by the container and the ALB target group"
}

variable "app_image_tag" {
  type        = string
  description = "Existing image tag in the app ECR repository. Null disables the ECS runtime."
  default     = null

  validation {
    condition     = var.app_image_tag == null ? true : can(regex("^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$", var.app_image_tag))
    error_message = "app_image_tag must be null or a valid Docker image tag."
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
  type     = string
  default  = "aiops/was"
  nullable = false
  validation {
    condition     = can(regex("^[a-zA-Z0-9/_+=.@-]{1,512}$", var.was_secret_name))
    error_message = "Use a Secrets Manager name, never a secret value or ARN."
  }
}

variable "was_https_enabled" {
  type     = bool
  default  = false
  nullable = false
}

variable "expected_image_digest" {
  type        = string
  description = "Fail before deployment if the ECR tag no longer resolves to this digest"
  default     = null
}

variable "was_db_url" {
  type        = string
  description = "Private JDBC URL passed as DB_URL to reviewed WAS releases. Null reads DB_URL from the WAS secret."
  default     = null

  validation {
    condition     = var.was_db_url == null ? true : can(regex("^jdbc:postgresql://[A-Za-z0-9.-]+:[0-9]{1,5}/[A-Za-z0-9_]+$", var.was_db_url))
    error_message = "was_db_url must be null or jdbc:postgresql://<host>:<port>/<database> without credentials or parameters."
  }
}

variable "was_redis_endpoint" {
  type = object({
    host = string
    port = number
  })
  description = "Private Redis address passed as REDIS_HOST and REDIS_PORT to reviewed WAS releases, which then also read REDIS_PASSWORD from the WAS secret. Null omits all three."
  default     = null
}

variable "was_log_forwarder" {
  type = object({
    image_digest = string
    mongo_host   = string
    mongo_db     = string
  })
  description = "tripadvisor/fluentd digest and MongoDB target of the log forwarder sidecar added to reviewed WAS releases, which reads MONGO_LOG_USER and MONGO_LOG_PASSWORD from the WAS secret. Null keeps the json-file driver, so the logs stay on the host."
  default     = null
}

variable "was_db_direct_url" {
  type        = string
  description = "Direct PostgreSQL JDBC URL passed as DB_DIRECT_URL to reviewed WAS releases for Flyway and Spring Batch metadata. Null omits it."
  default     = null

  validation {
    condition     = var.was_db_direct_url == null ? true : can(regex("^jdbc:postgresql://[A-Za-z0-9.-]+:[0-9]{1,5}/[A-Za-z0-9_]+$", var.was_db_direct_url))
    error_message = "was_db_direct_url must be null or jdbc:postgresql://<host>:<port>/<database> without credentials or parameters."
  }
}

variable "was_db_read_url" {
  type        = string
  description = "JDBC URL passed as DB_READ_URL to reviewed WAS releases for read-only transactions. Null omits it."
  default     = null

  validation {
    condition     = var.was_db_read_url == null ? true : can(regex("^jdbc:postgresql://[A-Za-z0-9.-]+:[0-9]{1,5}/[A-Za-z0-9_]+$", var.was_db_read_url))
    error_message = "was_db_read_url must be null or jdbc:postgresql://<host>:<port>/<database> without credentials or parameters."
  }
}

variable "cadvisor" {
  type = map(object({
    image   = string
    port    = number
    options = string
    args    = string
  }))
  description = "cAdvisor unit of the ECS hosts, keyed \"cadvisor\". Empty runs none."
  default     = {}
  nullable    = false
}

variable "monitoring_security_group_ids" {
  type        = list(string)
  description = "Monitoring security group allowed to scrape cAdvisor on the ECS hosts. Empty creates no rule."
  default     = []
  nullable    = false
}

variable "consoles" {
  type = map(object({
    ip          = string
    port        = number
    health_path = string
    priority    = number
    methods     = optional(list(string), [])
  }))
  description = "Operator consoles published on the ALB, keyed by subdomain. Empty methods allows every method. Needs was_https_enabled."
  default     = {}
  nullable    = false
}
