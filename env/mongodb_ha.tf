variable "mongodb_ha" {
  description = "Single-AZ MongoDB simulation. Null keeps the stack disabled."
  type = object({
    ami_id     = string
    secret_arn = string
  })
  default = null
}

module "mongodb_ha" {
  count  = var.mongodb_ha == null ? 0 : 1
  source = "../modules/mongodb_ha"

  name                  = var.name
  region                = var.region
  config                = var.mongodb_ha
  vpc_id                = module.network.vpc_id
  data_subnet_id        = module.network.primary.data_subnet_id
  data_az               = module.network.primary.data_subnet_availability_zone
  app_security_group_id = module.common.security_group_ids.app
  monitoring_enabled    = var.observability_images != null
  monitoring_sg_id      = module.observability.monitoring_sg_id
}

output "mongodb_ha" {
  description = "Replica Set seeds, persistent volumes and private exporter targets."
  value       = one(module.mongodb_ha[*].cluster)
}
