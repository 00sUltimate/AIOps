module "network" {
  source = "../modules/network"

  name                  = var.name
  tags                  = var.tags
  vpc_cidr              = var.network_vpc_cidr
  availability_zone_ids = var.network_availability_zone_ids
}

module "compute" {
  source = "../modules/compute"

  name = var.name
  tags = var.tags
}

module "storage" {
  source = "../modules/storage"

  name = var.name
  tags = var.tags
}

module "observability" {
  source = "../modules/observability"

  name = var.name
  tags = var.tags
}

module "common" {
  source = "../modules/common"

  name     = var.name
  tags     = var.tags
  vpc_id   = module.network.vpc_id
  app_port = var.app_port
}
