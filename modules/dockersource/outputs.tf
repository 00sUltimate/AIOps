output "repository_urls" {
  description = "ECR repository URLs when managed by this module."
  value       = { for image, repository in aws_ecr_repository.image : image => repository.repository_url }
}
