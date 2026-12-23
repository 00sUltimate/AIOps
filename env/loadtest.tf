variable "loadtest_enabled" {
  type        = bool
  description = "Run one public-subnet k6 host managed through Session Manager"
  default     = false
  nullable    = false
}

variable "loadtest_ssh" {
  type = object({
    key_name    = string
    source_cidr = string
  })
  description = "Optional existing EC2 key pair and one client IPv4 /32 for direct SSH"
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
  description = "Public EC2 address and connection details after k6 installation, null when disabled"
  value       = one(module.loadtest[*].connection)
}
