variable "name" {
  type        = string
  description = "Name prefix for resources in this module"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to resources in this module"
  default     = {}
}

variable "images" {
  type = object({
    postgres  = string
    pgbouncer = string
  })
  description = "ECR digests of tripadvisor/postgres and tripadvisor/pgbouncer. Null leaves storage disabled."
  default     = null

  validation {
    condition = var.images == null ? true : alltrue([
      for digest in values(var.images) : can(regex("^sha256:[0-9a-f]{64}$", digest))
    ])
    error_message = "Both PostgreSQL and PgBouncer images must be SHA-256 digests such as sha256:<64 hex>."
  }
}

variable "region" {
  type        = string
  description = "AWS region of the data hosts, their secret and their ECR repositories"
}

variable "was_secret_name" {
  type        = string
  description = "Secrets Manager JSON secret whose DB_USERNAME and DB_PASSWORD become the app database account"
  default     = "aiops/was"
  nullable    = false
}

variable "data_secret_name" {
  type        = string
  description = "Secrets Manager JSON secret whose PG_REPLICATION_PASSWORD and PG_MONITOR_PASSWORD become the replication and monitoring account passwords"
  default     = "aiops/data"
  nullable    = false
}

variable "exporter_images" {
  type        = map(string)
  description = "Public image digests keyed by exporter (node, postgres, pgbouncer). A missing or null digest skips that exporter."
  default     = {}
  nullable    = false

  # object 타입은 모르는 키를 조용히 버리므로 map으로 받아 거부한다.
  validation {
    condition     = length(setsubtract(keys(var.exporter_images), ["node", "postgres", "pgbouncer"])) == 0
    error_message = "exporter_images only accepts the keys node, postgres and pgbouncer."
  }

  validation {
    condition = alltrue([
      for digest in values(var.exporter_images) : digest == null ? true : can(regex("^sha256:[0-9a-f]{64}$", digest))
    ])
    error_message = "Exporter images must be SHA-256 digests such as sha256:<64 hex>."
  }
}

variable "db_name" {
  type        = string
  description = "Application database created on first initialization and served through PgBouncer"
  default     = "tripadvisor"
  nullable    = false
}

variable "boot_generation" {
  type        = number
  description = "Written into both hosts' user data. Raising it replaces both hosts and keeps the data volume."
  default     = 0
  nullable    = false
}

variable "data_subnet_id" {
  type        = string
  description = "Data private subnet for both database hosts in the primary AZ"
}

variable "data_subnet_availability_zone" {
  type        = string
  description = "Availability Zone name of the data subnet, used by the PostgreSQL EBS volume"
}

variable "postgres_security_group_id" {
  type        = string
  description = "Common security group that permits PostgreSQL traffic from PgBouncer"
}

variable "pgbouncer_security_group_id" {
  type        = string
  description = "Common security group that permits PgBouncer traffic from the app"
}

variable "postgres_data_volume_size_gib" {
  type        = number
  description = "Size of the persistent PostgreSQL data volume in GiB"
  default     = 20
  nullable    = false

  validation {
    condition     = var.postgres_data_volume_size_gib >= 1 && floor(var.postgres_data_volume_size_gib) == var.postgres_data_volume_size_gib
    error_message = "postgres_data_volume_size_gib must be a positive integer."
  }
}

variable "cadvisor" {
  type = map(object({
    image   = string
    port    = number
    options = string
    args    = string
  }))
  description = "cAdvisor unit of both storage hosts, keyed \"cadvisor\". Empty runs none."
  default     = {}
  nullable    = false
}
