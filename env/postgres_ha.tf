# Separate opt-in stack. No replacement or migration of module.storage.
variable "postgres_ha" {
  description = "PostgreSQL HA and dual proxies with separate AMIs and secrets. Null creates no HA resources."
  type = object({
    ami_id                 = string
    proxy_ami_id           = string
    proxy_secret_arn       = string
    etcd_hosts             = list(string)
    etcd_security_group_id = string
    secret_arn             = string
  })
  default = null
}

module "postgres_ha" {
  count  = var.postgres_ha == null ? 0 : 1
  source = "../modules/postgres_ha"

  config                = var.postgres_ha
  name                  = var.name
  region                = var.region
  vpc_id                = module.network.vpc_id
  vpc_cidr              = module.network.vpc_cidr
  data_subnet_ids       = values(module.network.data_subnet_ids)
  app_security_group_id = module.common.security_group_ids.app
}

output "postgres_ha" {
  description = "Private PgBouncer writer and PostgreSQL ASG. Existing storage endpoints are unchanged."
  value       = one(module.postgres_ha[*].cluster)
}
