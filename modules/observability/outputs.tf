output "monitoring_sg_id" {
  description = "Monitoring security group for private scrape targets, null while disabled"
  value       = local.enabled ? var.security_group_id : null
}

output "instance_id" {
  description = "Private monitoring EC2 for Session Manager access"
  value       = one(aws_instance.monitoring[*].id)
}

output "private_ip" {
  description = "Private IPv4 address of the monitoring host. It survives host replacement."
  value       = one(aws_network_interface.monitoring[*].private_ip)
}

output "discovery" {
  description = "VPC and ECS service in which the host looks for scrape targets"
  value       = { vpc_id = var.vpc_id, was_service = var.was_service }
}

output "alertmanager_enabled" {
  description = "Whether the host runs Alertmanager, which needs both webhook inputs"
  value       = local.alertmanager_enabled
}
