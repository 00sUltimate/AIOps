variable "loadtest_enabled" {
  type        = bool
  description = "Run one public-subnet k6 host managed through Session Manager"
  default     = false
  nullable    = false
}

module "loadtest" {
  count  = var.loadtest_enabled ? 1 : 0
  source = "../modules/loadtest"

  name      = var.name
  region    = var.region
  tags      = var.tags
  vpc_id    = module.network.vpc_id
  subnet_id = module.network.primary_public_subnet_id
}

output "loadtest" {
  description = "Bastion network details and Session Manager target after k6 installation, null when disabled"
  value       = one(module.loadtest[*].connection)
}
