variable "region" {
  type        = string
  description = "AWS region"
  default     = "ap-northeast-2"
}

variable "state_bucket_name" {
  type        = string
  description = "Globally unique name of the S3 bucket holding terraform state"
}

variable "lock_table_name" {
  type        = string
  description = "Name of the DynamoDB table used for state locking"
  default     = "aiops-tfstate-lock"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to all resources"
  default     = {}
}
