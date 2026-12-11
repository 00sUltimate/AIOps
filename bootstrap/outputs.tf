output "state_bucket_name" {
  description = "S3 bucket for the env Terraform state"
  value       = aws_s3_bucket.state.id
}

output "lock_table_name" {
  description = "DynamoDB table for locking the env Terraform state"
  value       = aws_dynamodb_table.lock.name
}

output "state_region" {
  description = "AWS region of the state bucket and lock table"
  value       = var.region
}
