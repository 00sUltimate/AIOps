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
  description = "VPC in which to create the shared security groups"
  nullable    = false
}

variable "app_port" {
  type        = number
  description = "TCP port for requests and health checks from the ALB to the application"
  default     = 8080
  nullable    = false

  validation {
    condition     = var.app_port >= 1 && var.app_port <= 65535 && floor(var.app_port) == var.app_port
    error_message = "app_port must be an integer between 1 and 65535."
  }
}

variable "redis_enabled" {
  type        = bool
  description = "Create the Redis security group, app-to-Redis 6379 and its web egress"
  default     = false
  nullable    = false
}

variable "nginx_enabled" {
  type        = bool
  description = "Create the Nginx security group and the app-to-Nginx and Nginx-to-data-tier rules"
  default     = false
  nullable    = false
}

variable "mongodb_enabled" {
  type        = bool
  description = "Create the MongoDB security group and its web egress. Only the monitoring host (exporter ports), the core (27017) and, with was_log_store_enabled, Nginx (27017) may connect to it."
  default     = false
  nullable    = false
}

variable "monitoring_enabled" {
  type        = bool
  description = "Create the monitoring host security group, its web egress and its connections to the exporters and the WAS metrics port. Only the core may connect to it, on 9090."
  default     = false
  nullable    = false
}

variable "nginx_exclusive" {
  type        = bool
  description = "Remove the direct app rules to PgBouncer, PostgreSQL and Redis so that only the Nginx path remains"
  default     = false
  nullable    = false
}

variable "data_replicas" {
  type        = set(string)
  description = "Data tiers (postgres, redis, mongodb) whose replica node needs connections to its primary, plus app-to-Nginx 5433 for postgres"
  default     = []
  nullable    = false

  validation {
    condition     = length(setsubtract(var.data_replicas, ["postgres", "redis", "mongodb"])) == 0
    error_message = "data_replicas only accepts postgres, redis and mongodb."
  }
}

variable "was_log_store_enabled" {
  type        = bool
  description = "Create the app-to-Nginx and Nginx-to-MongoDB 27017 rules for the WAS logs. The app never reaches MongoDB directly."
  default     = false
  nullable    = false
}

variable "public_consoles_enabled" {
  type        = bool
  description = "Open the ALB to Grafana 3000 and Prometheus 9090 on the monitoring host and to the core 8080. Needs monitoring_enabled and core_enabled."
  default     = false
  nullable    = false
}

variable "core_enabled" {
  type        = bool
  description = "Create the core security group, its web egress and its connections with the monitoring host and MongoDB"
  default     = false
  nullable    = false
}
