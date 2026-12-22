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
