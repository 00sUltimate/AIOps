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

output "data_secret_name" {
  description = "Data tier secret the PostgreSQL host reads its replication and monitoring passwords from, null while disabled"
  value       = one(data.aws_secretsmanager_secret.data[*].name)
}

output "exporters" {
  description = "Names of the metric exporters each storage host runs"
  value       = { for role, exporters in local.exporters : role => keys(exporters) }
}
