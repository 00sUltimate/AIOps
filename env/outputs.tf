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

output "common" {
  description = "Shared security configuration for the AIOps environment"
  value = {
    security_group_ids        = module.common.security_group_ids
    app_instance_profile_name = module.common.app_instance_profile_name
  }
}

output "compute" {
  description = "ECR repository and ECS runtime endpoints"
  value = {
    repository_url      = module.compute.repository_url
    alb_dns_name        = module.compute.alb_dns_name
    https_host          = module.compute.https_host
    cluster_name        = module.compute.cluster_name
    service_name        = module.compute.service_name
    task_definition_arn = module.compute.task_definition_arn
    health_path         = var.app_health_path
    scale_out_asg_name  = module.compute.scale_out_asg_name
  }
}

output "storage" {
  description = "Private PostgreSQL and PgBouncer endpoints and the persistent data volume"
  value = {
    pgbouncer_endpoint      = module.storage.pgbouncer_endpoint
    postgres_endpoint       = module.storage.postgres_endpoint
    postgres_data_volume_id = module.storage.postgres_data_volume_id
  }
}

output "redis" {
  description = "Private Redis address and port for the app, null while disabled"
  value       = length(module.redis) == 0 ? null : { host = module.redis[0].private_ip, port = 6379 }
}

output "nginx" {
  description = "Private address of the single entry to the data tier (6432, 5432, 6379, 5433 with a PostgreSQL replica, and 27017 with was_log_store_enabled), null while disabled"
  value       = local.nginx_host
}

output "mongodb" {
  description = "Private MongoDB address and port and the persistent data volume, null while disabled"
  value       = length(module.mongodb) == 0 ? null : { host = module.mongodb[0].private_ip, port = 27017, data_volume_id = module.mongodb[0].data_volume_id }
}

output "observability" {
  description = "Monitoring host for Session Manager and its private address, null while disabled, and whether it runs Alertmanager"
  value = {
    instance_id          = module.observability.instance_id
    private_ip           = module.observability.private_ip
    alertmanager_enabled = module.observability.alertmanager_enabled
  }
}

output "core" {
  description = "Private address and port of the core, reachable only from the monitoring host. Null while disabled."
  value       = length(module.core) == 0 ? null : { host = module.core[0].private_ip, port = 8080 }
}

output "consoles" {
  description = "Public host names of the operator consoles, null while public_consoles_enabled is false"
  value       = var.public_consoles_enabled ? module.compute.console_hosts : null
}

output "web" {
  description = "CloudFront distribution serving the web bundle, null while disabled"
  value = {
    distribution_id          = one(module.web[*].distribution.id)
    distribution_domain_name = one(module.web[*].distribution.domain_name)
  }
}
