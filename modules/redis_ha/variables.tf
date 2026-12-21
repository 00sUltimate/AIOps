variable "config" {
  type = object({
    ami_id     = string
    secret_arn = string
  })
  nullable = false
  validation {
    condition = (
      can(regex("^ami-([a-f0-9]{8}|[a-f0-9]{17})$", var.config.ami_id)) &&
      can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[a-zA-Z0-9/_+=.@-]+$", var.config.secret_arn))
    )
    error_message = "Supply a Redis AMI ID and a Secrets Manager ARN."
  }
}

variable "name" {
  type = string
  validation {
    condition     = can(regex("^[a-zA-Z0-9-]{1,24}$", var.name))
    error_message = "Use a cluster name of 1 to 24 letters, digits or hyphens."
  }
}

variable "region" {
  type = string
}
variable "vpc_id" {
  type = string
}
variable "data_subnet_id" {
  type = string
}
variable "data_route_table_id" {
  type = string
}
variable "app_security_group_id" {
  type = string
}
variable "monitoring_enabled" {
  type = bool
}
variable "monitoring_sg_id" {
  type    = string
  default = null
}
