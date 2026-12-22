output "private_ip" {
  description = "Private IPv4 address of the host, available once it reports ready"
  value       = var.stable_address ? aws_network_interface.this[0].private_ip : aws_instance.this.private_ip

  depends_on = [terraform_data.ready]
}

output "data_volume_id" {
  description = "ID of the separate data volume, null without one"
  value       = one(aws_ebs_volume.data[*].id)
}

output "wiring" {
  description = "Image, size, network placement, plain environment, secret key names, data volume, exporters and boot settings the host is planned with"
  value = {
    image_repository   = var.image.repository
    image_digest       = var.image.digest
    subnet_id          = var.stable_address ? aws_network_interface.this[0].subnet_id : aws_instance.this.subnet_id
    security_group_ids = var.stable_address ? aws_network_interface.this[0].security_groups : aws_instance.this.vpc_security_group_ids
    stable_address     = var.stable_address
    instance_type      = aws_instance.this.instance_type
    environment        = var.environment
    secret_name        = var.secret_name
    secret_env         = var.secret_env
    secret_files       = var.secret_files
    data_volume        = var.data_volume
    stop_timeout       = var.stop_timeout
    ready_command      = var.ready_command
    boot_generation    = var.boot_generation
    exporters          = var.exporters
  }
}
