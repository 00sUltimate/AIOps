variable "dockersource_release_tags" {
  description = "Published DockerSource commit SHA per image. Null keeps the Compose rollout disabled."
  type        = map(string)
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

  name         = var.name
  account_id   = var.aws_account_id
  region       = var.region
  release_tags = var.dockersource_release_tags
  targets      = var.dockersource_targets
}

output "dockersource_release" {
  description = "Reviewed DockerSource tags and ECR digests by image."
  value       = module.dockersource.release
}
