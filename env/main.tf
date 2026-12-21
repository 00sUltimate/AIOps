module "network" {
  source = "../modules/network"

  name                  = var.name
  tags                  = var.tags
  vpc_cidr              = var.network_vpc_cidr
  availability_zone_ids = var.network_availability_zone_ids
}

module "compute" {
  source = "../modules/compute"

  name                         = var.name
  tags                         = var.tags
  vpc_id                       = module.network.vpc_id
  public_subnet_ids            = values(module.network.public_subnet_ids)
  primary_app_subnet_id        = module.network.primary.app_subnet_id
  scale_out_app_subnet_id      = module.network.scale_out.app_subnet_id
  alb_security_group_id        = module.common.security_group_ids.alb
  app_security_group_id        = module.common.security_group_ids.app
  app_instance_profile_name    = module.common.app_instance_profile_name
  app_instance_role_name       = module.common.app_instance_role_name
  app_port                     = var.app_port
  app_image_tag                = var.was_release == null ? var.app_image_tag : var.was_release.tag
  expected_image_digest        = try(var.was_release.digest, null)
  existing_ecr_repository_name = var.existing_ecr_repository_name
  app_health_path              = var.app_health_path
}

module "storage" {
  source = "../modules/storage"

  name                          = var.name
  tags                          = var.tags
  ami_ids                       = var.storage_ami_ids
  data_subnet_id                = module.network.primary.data_subnet_id
  data_subnet_availability_zone = module.network.primary.data_subnet_availability_zone
  postgres_security_group_id    = module.common.security_group_ids.postgres
  pgbouncer_security_group_id   = module.common.security_group_ids.pgbouncer
  postgres_data_volume_size_gib = var.postgres_data_volume_size_gib
}

module "observability" {
  source = "../modules/observability"

  name            = var.name
  tags            = var.tags
  enabled         = var.observability_enabled
  vpc_id          = module.network.vpc_id
  app_subnet_id   = module.network.primary.app_subnet_id
  alb_dns_name    = module.compute.alb_dns_name
  app_health_path = var.app_health_path
}

module "common" {
  source = "../modules/common"

  name     = var.name
  tags     = var.tags
  vpc_id   = module.network.vpc_id
  app_port = var.app_port
}

module "dockersource" {
  source = "../modules/dockersource"

  name                = var.name
  account_id          = var.aws_account_id
  region              = var.region
  manage_repositories = var.dockersource_manage_repositories
  release             = var.dockersource_release
  targets             = var.dockersource_targets
}
