variable "name" {
  type        = string
  description = "Name prefix for resources in this module"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to resources in this module"
  default     = {}
}

variable "bucket_name" {
  type        = string
  description = "Existing S3 bucket that holds the web bundle"
}

variable "domain" {
  type        = string
  description = "Public web domain served by CloudFront"
}

variable "zone_name" {
  type        = string
  description = "Public Route 53 hosted zone that contains the web domain"
}

variable "api_origin_domain" {
  type        = string
  description = "HTTPS domain that receives /api/* requests"
}
