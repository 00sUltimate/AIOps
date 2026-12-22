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
  description = "Create the Nginx security group and route every app connection to the data tier through it instead of directly"
  default     = false
  nullable    = false
}
