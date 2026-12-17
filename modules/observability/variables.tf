variable "name" {
  type        = string
  description = "Name prefix for resources in this module"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to resources in this module"
  default     = {}
}

variable "enabled" {
  type        = bool
  description = "Start the private monitoring host once the WAS application is enabled"
  default     = false
  nullable    = false
}

variable "vpc_id" {
  type        = string
  description = "VPC for the monitoring host security group"
}

variable "app_subnet_id" {
  type        = string
  description = "Primary app private subnet for the monitoring host"
}

variable "alb_dns_name" {
  type        = string
  description = "DNS name of the Compute WAS load balancer"
}

variable "app_health_path" {
  type        = string
  description = "HTTP path for application health checks"
  default     = "/health"
  nullable    = false

  validation {
    condition     = length(var.app_health_path) <= 1024 && can(regex("^/[A-Za-z0-9_./-]*$", var.app_health_path))
    error_message = "Use an absolute path such as /health or /healthz."
  }
}
