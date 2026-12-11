variable "name" {
  type        = string
  description = "Name prefix for resources in this module"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to resources in this module"
  default     = {}
}

variable "ami_ids" {
  type = object({
    postgres  = string
    pgbouncer = string
  })
  description = "Prepared Linux x86_64 AMIs for PostgreSQL and PgBouncer. Null leaves storage disabled."
  default     = null

  validation {
    condition = var.ami_ids == null ? true : alltrue([
      for ami in values(var.ami_ids) : can(regex("^ami-([0-9a-f]{8}|[0-9a-f]{17})$", ami))
    ])
    error_message = "Both PostgreSQL and PgBouncer must have valid AMI IDs."
  }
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
