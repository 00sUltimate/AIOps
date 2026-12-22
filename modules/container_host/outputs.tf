output "private_ip" {
  description = "Private IPv4 address of the host, available once it reports ready"
  value       = aws_instance.this.private_ip

  depends_on = [terraform_data.ready]
}

output "wiring" {
  description = "Image, network placement, plain environment and boot settings the host is planned with"
  value = {
    image_repository   = var.image.repository
    image_digest       = var.image.digest
    subnet_id          = aws_instance.this.subnet_id
    security_group_ids = aws_instance.this.vpc_security_group_ids
    environment        = var.environment
    ready_command      = var.ready_command
    boot_generation    = var.boot_generation
  }
}
