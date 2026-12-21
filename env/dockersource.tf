variable "dockersource_release_tag" {
  description = "Full DockerSource commit SHA published to ECR. Null keeps the Compose rollout disabled."
  type        = string
  default     = null
}

variable "dockersource_targets" {
  description = "Existing SSM-managed Linux EC2 instances and their Compose service-to-image mappings."
  type = map(object({
    instance_id  = string
    project_name = string
    compose_file = string
    services     = map(string)
  }))
  default  = {}
  nullable = false
}

module "dockersource" {
  source = "../modules/dockersource"

  name        = var.name
  account_id  = var.aws_account_id
  region      = var.region
  release_tag = var.dockersource_release_tag
  targets     = var.dockersource_targets
}

output "dockersource_release" {
  description = "Reviewed DockerSource release tag and ECR digests."
  value       = module.dockersource.release
}
