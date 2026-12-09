module "network" {
  source = "../modules/network"

  name = var.name
  tags = var.tags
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

  name = var.name
  tags = var.tags
}
