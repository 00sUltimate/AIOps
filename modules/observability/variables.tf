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
