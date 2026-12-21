variable "name" {
  type = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{1,48}$", var.name))
    error_message = "Use a deployment name of 1 to 48 letters, numbers, periods, underscores or hyphens."
  }
}

variable "account_id" {
  type = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "Provide a 12-digit AWS account ID."
  }
}

variable "region" {
  type = string

  validation {
    condition     = can(regex("^[a-z0-9]+(-[a-z0-9]+)+$", var.region))
    error_message = "Provide a valid AWS region name."
  }
}

variable "release_tags" {
  type    = map(string)
  default = null

  validation {
    condition = var.release_tags == null ? true : (
      toset(keys(var.release_tags)) == toset(["alertmanager", "grafana", "mongodb", "nginx", "pgbouncer", "postgres", "prometheus", "redis"]) &&
      alltrue([for tag in values(var.release_tags) : can(regex("^([0-9a-f]{40}|[0-9a-f]{64})$", tag))])
    )
    error_message = "Provide a full DockerSource commit SHA for each of the eight ECR images."
  }
}

variable "targets" {
  type = map(object({
    instance_id  = string
    project_name = string
    compose_file = string
    services     = map(string)
  }))
  default  = {}
  nullable = false

  validation {
    condition = alltrue([
      for name, config in var.targets : (
        can(regex("^[a-z0-9][a-z0-9-]{0,31}$", name)) &&
        can(regex("^i-[0-9a-f]{17}$", config.instance_id)) &&
        can(regex("^[a-z0-9][a-z0-9_-]*$", config.project_name)) &&
        can(regex("^(/[A-Za-z0-9_-][A-Za-z0-9_.-]*)+\\.ya?ml$", config.compose_file)) &&
        length(config.services) > 0 &&
        alltrue([for service in keys(config.services) : can(regex("^[A-Za-z0-9][A-Za-z0-9_.-]*$", service))])
      )
      ]) && length(distinct([
        for config in values(var.targets) : "${config.instance_id}/${config.project_name}"
    ])) == length(var.targets)
    error_message = "Each target needs a unique EC2/Compose project, an absolute Compose YAML path and at least one valid service name."
  }
}
