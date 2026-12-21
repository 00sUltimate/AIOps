variable "dockersource_manage_repositories" {
  type        = bool
  default     = false
  description = "Manage the eight DockerSource ECR repositories in this Terraform state."
  nullable    = false
}

variable "dockersource_release" {
  type = object({
    tag     = string
    digests = map(string)
  })
  default     = null
  description = "The reviewed DockerSource release manifest produced by CD ECR."
}

variable "dockersource_targets" {
  type = map(object({
    instance_id  = string
    project_name = string
    compose_file = string
    services     = map(string)
  }))
  default     = {}
  description = "Prepared SSM-managed EC2 hosts and Compose service-to-image mappings."
  nullable    = false
}

output "dockersource_repositories" {
  description = "Terraform-managed DockerSource ECR repository URLs."
  value       = module.dockersource.repository_urls
}
