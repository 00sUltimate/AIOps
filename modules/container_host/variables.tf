variable "name" {
  type        = string
  description = "Workload name used for the container, its systemd unit, the readiness line and aiops-host-<name> IAM names"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,29}$", var.name))
    error_message = "name must be lowercase letters, digits and hyphens, starting with a letter, at most 30 characters."
  }
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to resources in this module"
  default     = {}
}

variable "region" {
  type        = string
  description = "AWS region of the host, its secret and its ECR repository"
}

variable "subnet_id" {
  type        = string
  description = "Private subnet whose outbound traffic reaches ECR, Secrets Manager and the package mirrors"
}

variable "security_group_id" {
  type        = string
  description = "Security group attached to the host"
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type of the host"
  nullable    = false
}

variable "image" {
  type = object({
    repository = string
    digest     = string
  })
  description = "ECR repository name and SHA-256 digest of the container image"
  nullable    = false

  validation {
    condition     = can(regex("^sha256:[0-9a-f]{64}$", var.image.digest))
    error_message = "image.digest must be a SHA-256 digest such as sha256:<64 hex>."
  }
}

variable "environment" {
  type        = map(string)
  description = "Plain container environment variables. They are written into the user data, so never put secrets here."
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for key, value in var.environment : can(regex("^[A-Za-z_][A-Za-z0-9_]*$", key)) && !can(regex("[\r\n]", value))
    ])
    error_message = "environment keys must be shell-style variable names and values must not contain line breaks."
  }
}

variable "secret_name" {
  type        = string
  description = "Secrets Manager JSON secret read on the host at every container start. Null skips it and its permission."
  default     = null
}

variable "secret_env" {
  type        = map(string)
  description = "Container environment variable name to the key of secret_name whose value it receives"
  default     = {}
  nullable    = false

  validation {
    condition     = alltrue([for key in keys(var.secret_env) : can(regex("^[A-Za-z_][A-Za-z0-9_]*$", key))])
    error_message = "secret_env keys must be shell-style variable names."
  }

  validation {
    condition     = length(var.secret_env) == 0 || var.secret_name != null
    error_message = "secret_env needs secret_name."
  }
}

variable "ready_command" {
  type        = string
  description = "Shell command run on the host after the container starts. The host reports READY once it succeeds within about 4 minutes."
  nullable    = false
}

variable "boot_generation" {
  type        = number
  description = "Written into the user data. Raising it replaces the host."
  default     = 0
  nullable    = false
}
