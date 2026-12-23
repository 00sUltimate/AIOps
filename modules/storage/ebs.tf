# 볼륨을 지울 때 남긴 스냅샷이다. ids는 최신순이고, 없으면 빈 목록이라 첫 배포도 된다.
data "aws_ebs_snapshot_ids" "postgres_data" {
  count = local.enabled ? 1 : 0

  owners = ["self"]

  filter {
    name   = "tag:Name"
    values = ["${var.name}-postgres-data"]
  }

  filter {
    name   = "status"
    values = ["completed"]
  }
}

resource "aws_ebs_volume" "postgres_data" {
  count = local.enabled ? 1 : 0

  availability_zone = var.data_subnet_availability_zone
  type              = "gp3"
  size              = var.postgres_data_volume_size_gib
  encrypted         = true
  snapshot_id       = try(data.aws_ebs_snapshot_ids.postgres_data[0].ids[0], null)
  final_snapshot    = true

  tags = merge(var.tags, { Name = "${var.name}-postgres-data" })

  lifecycle {
    # 새 스냅샷이 생겨도 쓰고 있는 볼륨이 교체되지 않게 한다.
    ignore_changes = [snapshot_id]
  }
}

resource "aws_volume_attachment" "postgres_data" {
  count = local.enabled ? 1 : 0

  device_name                    = "/dev/sdf"
  volume_id                      = aws_ebs_volume.postgres_data[0].id
  instance_id                    = aws_instance.postgres[0].id
  stop_instance_before_detaching = true
}
