variable "region" {
  type        = string
  description = "AWS region"
  default     = "ap-northeast-2"
}

variable "name" {
  type        = string
  description = "Name prefix for all resources"
  default     = "aiops"
}

variable "tags" {
  type        = map(string)
  description = "Default tags applied to all resources"
  default     = {}
}
