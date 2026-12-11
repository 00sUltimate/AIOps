output "network" {
  description = "VPC, subnet IDs, and workload placement for the AIOps environment"
  value = {
    vpc_id            = module.network.vpc_id
    vpc_cidr          = module.network.vpc_cidr
    public_subnet_ids = module.network.public_subnet_ids
    app_subnet_ids    = module.network.app_subnet_ids
    data_subnet_ids   = module.network.data_subnet_ids
    primary           = module.network.primary
    scale_out         = module.network.scale_out
  }
}
