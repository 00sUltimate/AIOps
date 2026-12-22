variable "redis_ha" {
  description = "Single-AZ Redis simulation. Null keeps the stack disabled."
  type = object({
    ami_id     = string
    secret_arn = string
  })
  default = null
}

module "redis_ha" {
  count  = var.redis_ha == null ? 0 : 1
  source = "../modules/redis_ha"

  name                  = var.name
  region                = var.region
  config                = var.redis_ha
  vpc_id                = module.network.vpc_id
  data_subnet_id        = module.network.primary.data_subnet_id
  data_route_table_id   = module.network.data_route_table_id
  app_security_group_id = module.common.security_group_ids.app
  monitoring_enabled    = var.observability_images != null
  monitoring_sg_id      = module.observability.monitoring_sg_id
}

output "redis_ha" {
  description = "Private Sentinel seeds and exporter targets. The Redis primary changes at runtime."
  value       = one(module.redis_ha[*].cluster)
}
