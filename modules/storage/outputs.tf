output "pgbouncer_endpoint" {
  description = "Private address and port for app clients, once PgBouncer is configured"
  value = local.enabled ? {
    host = aws_instance.data["pgbouncer"].private_ip
    port = 6432
  } : null
}

output "postgres_endpoint" {
  description = "Private address and port for PgBouncer to use as its PostgreSQL backend"
  value = local.enabled ? {
    host = aws_instance.data["postgres"].private_ip
    port = 5432
  } : null
}

output "postgres_data_volume_id" {
  description = "ID of the separate PostgreSQL data volume"
  value       = one(aws_ebs_volume.postgres_data[*].id)
}
