output "monitoring_sg_id" {
  description = "Monitoring security group for private scrape targets"
  value       = one(aws_security_group.monitoring[*].id)
}

output "instance_id" {
  description = "Private monitoring EC2 for Session Manager access"
  value       = one(aws_instance.monitoring[*].id)
}

output "probe_url" {
  description = "WAS health endpoint checked by the monitoring stack"
  value       = var.enabled ? local.probe_url : null
}
