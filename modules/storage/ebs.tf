resource "aws_ebs_volume" "postgres_data" {
  count = local.enabled ? 1 : 0

  availability_zone = var.data_subnet_availability_zone
  type              = "gp3"
  size              = var.postgres_data_volume_size_gib
  encrypted         = true

  tags = merge(var.tags, { Name = "${var.name}-postgres-data" })

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_volume_attachment" "postgres_data" {
  count = local.enabled ? 1 : 0

  device_name                    = "/dev/sdf"
  volume_id                      = aws_ebs_volume.postgres_data[0].id
  instance_id                    = aws_instance.data["postgres"].id
  stop_instance_before_detaching = true
}
