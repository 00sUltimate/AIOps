output "pgbouncer_endpoint" {
  description = "Private address and port for app clients, available once both hosts report ready"
  value = local.enabled ? {
    host = aws_instance.pgbouncer[0].private_ip
    port = 6432
  } : null

  depends_on = [terraform_data.ready]
}

output "postgres_endpoint" {
  description = "Private PostgreSQL address and port for direct app connections, available once both hosts report ready"
  value = local.enabled ? {
    host = aws_instance.postgres[0].private_ip
    port = 5432
  } : null

  depends_on = [terraform_data.ready]
}

output "postgres_data_volume_id" {
  description = "ID of the separate PostgreSQL data volume"
  value       = one(aws_ebs_volume.postgres_data[*].id)
}
