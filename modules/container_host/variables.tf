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

variable "stable_address" {
  type        = bool
  description = "Keep the private IPv4 address when the host is replaced, by attaching a separate network interface"
  default     = false
  nullable    = false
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

variable "secret_files" {
  type        = map(string)
  description = "Absolute container path to the key of secret_name whose single-line value is mounted there as a read-only file"
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for path, key in var.secret_files : can(regex("^/[A-Za-z0-9._/-]+$", path)) && can(regex("^[A-Za-z_][A-Za-z0-9_]*$", key))
    ])
    error_message = "secret_files keys must be absolute container paths and values must be shell-style names of secret keys."
  }

  validation {
    condition     = length(var.secret_files) == 0 || var.secret_name != null
    error_message = "secret_files needs secret_name."
  }

  validation {
    condition     = length(setintersection(values(var.secret_files), keys(var.secret_env))) == 0
    error_message = "A secret_files key must not also be a secret_env variable, because it is removed from the container environment."
  }
}

variable "data_volume" {
  type = object({
    size_gib          = number
    availability_zone = string
    container_path    = string
  })
  description = "Encrypted EBS volume mounted at container_path. It survives host replacement and leaves a snapshot when deleted. Null keeps no data."
  default     = null

  validation {
    condition     = var.data_volume == null ? true : var.data_volume.size_gib >= 1 && floor(var.data_volume.size_gib) == var.data_volume.size_gib
    error_message = "data_volume.size_gib must be a positive integer."
  }
}

variable "standby" {
  type = object({
    availability_zone    = string
    metrics_role         = string
    root_volume_size_gib = optional(number)
  })
  description = "Run the host as a Spot node of an Auto Scaling group of 0 to 1 instances, starting at 0, behind a fixed private address instead of as one EC2 instance. availability_zone must be the zone of subnet_id, metrics_role is the role of the primary it backs. The node keeps no data. Null runs the single instance."
  default     = null

  validation {
    condition     = var.standby == null || var.data_volume == null
    error_message = "standby cannot be combined with data_volume, because the node is replaced freely and keeps no data."
  }

  validation {
    condition     = var.standby == null ? true : can(regex("^[a-z]{2}(-[a-z]+)+-[0-9][a-z]$", var.standby.availability_zone))
    error_message = "standby.availability_zone must be an availability zone name such as ap-northeast-2a."
  }

  validation {
    condition     = var.standby == null ? true : can(regex("^[a-z][a-z0-9-]{0,29}$", var.standby.metrics_role))
    error_message = "standby.metrics_role must be lowercase letters, digits and hyphens, starting with a letter, at most 30 characters."
  }

  # AMI 스냅샷(8GiB)보다 작으면 계획은 통과하고 ASG가 노드를 띄울 때마다 실패한다.
  validation {
    condition = try(var.standby.root_volume_size_gib, null) == null ? true : (
      var.standby.root_volume_size_gib >= 8 && floor(var.standby.root_volume_size_gib) == var.standby.root_volume_size_gib
    )
    error_message = "standby.root_volume_size_gib must be an integer of at least 8, the size of the AMI."
  }
}

variable "stop_timeout" {
  type        = number
  description = "Seconds the container gets to stop before it is killed"
  default     = 30
  nullable    = false

  # systemd의 기본 종료 상한 90초가 먼저 오면 유예가 의미 없다.
  validation {
    condition     = var.stop_timeout >= 1 && var.stop_timeout <= 80 && floor(var.stop_timeout) == var.stop_timeout
    error_message = "stop_timeout must be an integer between 1 and 80, below the 90 seconds systemd allows."
  }
}

variable "ready_command" {
  type        = string
  description = "Shell command run on the host after the container starts. The host reports READY once it succeeds. It is tried 46 times, 5 seconds apart, and its own run time adds to the 15 minute limit of the gate."
  nullable    = false
}

variable "boot_generation" {
  type        = number
  description = "Written into the user data. Raising it replaces the host."
  default     = 0
  nullable    = false
}

variable "exporters" {
  type = map(object({
    image   = string
    port    = number
    options = optional(string, "")
    args    = optional(string, "")
    env     = optional(map(string), {})
  }))
  description = "Metric exporters run beside the container, keyed by name. The one named like the host, or like standby.metrics_role, restarts with its container. options and args are written into the user data, so never put secrets there. env maps an exporter variable to the secret_env variable whose value it receives."
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for name, exporter in var.exporters :
      can(regex("^[a-z][a-z0-9-]*$", name)) && can(regex("^[a-z0-9./_-]+@sha256:[0-9a-f]{64}$", exporter.image)) &&
      !can(regex("[\r\n]", "${exporter.options}${exporter.args}"))
    ])
    error_message = "exporters need lowercase names, images pinned as <repository>@sha256:<64 hex>, and options and args without line breaks."
  }

  validation {
    condition = alltrue(flatten([
      for exporter in values(var.exporters) : [for name in keys(exporter.env) : can(regex("^[A-Za-z_][A-Za-z0-9_]*$", name))]
    ]))
    error_message = "exporters env keys must be shell-style variable names."
  }

  # 없는 이름을 두면 수집기가 빈 비밀번호로 조용히 뜬다.
  validation {
    condition = alltrue([
      for exporter in values(var.exporters) : length(setsubtract(values(exporter.env), keys(var.secret_env))) == 0
    ])
    error_message = "exporters env values must name variables in secret_env."
  }
}
