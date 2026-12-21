variable "config" {
  type = object({
    ami_id                 = string
    proxy_ami_id           = string
    proxy_secret_arn       = string
    etcd_hosts             = list(string)
    etcd_security_group_id = string
    secret_arn             = string
  })
  nullable = false

  validation {
    condition = (
      alltrue([for id in [var.config.ami_id, var.config.proxy_ami_id] : can(regex("^ami-([a-f0-9]{8}|[a-f0-9]{17})$", id))]) &&
      can(regex("^sg-([a-f0-9]{8}|[a-f0-9]{17})$", var.config.etcd_security_group_id)) &&
      var.config.secret_arn != var.config.proxy_secret_arn &&
      alltrue([for arn in [var.config.secret_arn, var.config.proxy_secret_arn] :
        can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[a-zA-Z0-9/_+=.@-]+$", arn))
      ])
    )
    error_message = "Provide DB and proxy AMIs, the etcd security group and distinct DB and proxy secret ARNs."
  }

  validation {
    condition = (
      length(var.config.etcd_hosts) == 3 &&
      length(distinct(var.config.etcd_hosts)) == 3 &&
      alltrue([for h in var.config.etcd_hosts : can(regex("^[a-z0-9][a-z0-9.-]*[a-z0-9]$", h))])
    )
    error_message = "Supply three distinct private etcd hostnames or IPv4 addresses without schemes or ports."
  }
}

variable "name" {
  type = string
  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]{1,24}$", var.name))
    error_message = "Use a unique alphanumeric cluster prefix of up to 24 characters, including hyphens or underscores."
  }
}

variable "region" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "data_subnet_ids" {
  type = list(string)
  validation {
    condition     = length(var.data_subnet_ids) == 2 && length(distinct(var.data_subnet_ids)) == 2
    error_message = "Use one private data subnet from each of two AZs."
  }
}

variable "app_security_group_id" {
  type = string
}
