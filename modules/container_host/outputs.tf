output "private_ip" {
  description = "Private IPv4 address of the host, available once it reports ready. A standby has no ready gate, so its address may have no node behind it."
  value       = local.separate_interface ? aws_network_interface.this[0].private_ip : aws_instance.this[0].private_ip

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
    subnet_id          = local.separate_interface ? aws_network_interface.this[0].subnet_id : aws_instance.this[0].subnet_id
    security_group_ids = local.separate_interface ? aws_network_interface.this[0].security_groups : aws_instance.this[0].vpc_security_group_ids
    stable_address     = local.separate_interface
    instance_type      = one(concat(aws_instance.this[*].instance_type, aws_launch_template.this[*].instance_type))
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

# 준비 게이트에 의존하지 않아야 이 주소를 쓰는 쪽이 호스트의 부팅을 기다리거나 함께 실패하지 않는다.
output "stable_ip" {
  description = "Private IPv4 address of the separate network interface, available before the host is ready. Null without stable_address or standby."
  value       = one(aws_network_interface.this[*].private_ip)
}

output "role_name" {
  description = "IAM role of the host, for attaching the permissions its container needs"
  value       = aws_iam_role.this.name
}

output "asg_name" {
  description = "Name of the Auto Scaling group that runs the standby node, null without standby"
  value       = one(aws_autoscaling_group.this[*].name)
}
