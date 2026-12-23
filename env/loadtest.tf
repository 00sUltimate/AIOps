variable "loadtest_enabled" {
  type        = bool
  description = "Run one public-subnet k6 host with Session Manager and optional SSH"
  default     = false
  nullable    = false
}

variable "loadtest_ssh" {
  type = object({
    key_name    = string
    source_cidr = string
  })
  description = "Existing regional EC2 key pair and one allowed client IPv4 /32, or null for SSM only"
  default     = null
}

module "loadtest" {
  count  = var.loadtest_enabled ? 1 : 0
  source = "../modules/loadtest"

  name      = var.name
  region    = var.region
  tags      = var.tags
  vpc_id    = module.network.vpc_id
  subnet_id = module.network.primary_public_subnet_id
  ssh       = var.loadtest_ssh
}

output "loadtest" {
  description = "Bastion network, SSH and Session Manager targets after k6 installation, null when disabled"
  value       = one(module.loadtest[*].connection)
}
