variable "name" {
  type        = string
  description = "Name prefix for resources in this module"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to resources in this module"
  default     = {}
}

variable "vpc_cidr" {
  type        = string
  description = "IPv4 /16 network from which the module allocates six /24 subnets"
  default     = "10.42.0.0/16"
  nullable    = false

  validation {
    condition     = try(cidrnetmask(var.vpc_cidr) == "255.255.0.0" && split("/", var.vpc_cidr)[0] == cidrhost(var.vpc_cidr, 0), false)
    error_message = "vpc_cidr must be an IPv4 /16 network address such as 10.42.0.0/16."
  }
}

variable "availability_zone_ids" {
  type        = set(string)
  description = "Two regional Availability Zone IDs. If omitted, the first two sorted zone IDs are used."
  default     = null

  validation {
    condition     = var.availability_zone_ids == null ? true : length(var.availability_zone_ids) == 2
    error_message = "Provide exactly two distinct Availability Zone IDs."
  }
}
