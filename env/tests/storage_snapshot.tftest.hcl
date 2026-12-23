# 볼륨이 아직 없는 상태에서 시작해야 해서 storage.tftest.hcl과 나눈다. 빈 목록에서 plan이 실패하지 않음은 그쪽 run들이 확인한다.
mock_provider "aws" {}

variables {
  name                          = "aiops"
  region                        = "ap-northeast-2"
  data_subnet_id                = "subnet-0123456789abcdef0"
  data_subnet_availability_zone = "ap-northeast-2a"
  postgres_security_group_id    = "sg-00000000000000001"
  pgbouncer_security_group_id   = "sg-00000000000000002"
  images = {
    postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  }
}

# target이 준비 게이트를 빼므로 local-exec는 실행되지 않는다.
run "new_volume_from_latest_snapshot" {
  command = apply

  module {
    source = "../modules/storage"
  }

  plan_options {
    target = [aws_ebs_volume.postgres_data]
  }

  override_data {
    target = data.aws_ebs_snapshot_ids.postgres_data
    values = { ids = ["snap-00000000000000002", "snap-00000000000000001"] }
  }

  assert {
    condition = (
      aws_ebs_volume.postgres_data[0].snapshot_id == "snap-00000000000000002" &&
      data.aws_ebs_snapshot_ids.postgres_data[0].owners == tolist(["self"]) &&
      { for filter in data.aws_ebs_snapshot_ids.postgres_data[0].filter : filter.name => one(filter.values) } == {
        "tag:Name" = aws_ebs_volume.postgres_data[0].tags.Name
        status     = "completed"
      }
    )
    error_message = "A new volume must start from the latest completed snapshot this account took of the volume with the same name."
  }
}

run "newer_snapshot_keeps_volume" {
  command = plan

  module {
    source = "../modules/storage"
  }

  plan_options {
    target = [aws_ebs_volume.postgres_data]
  }

  override_data {
    target = data.aws_ebs_snapshot_ids.postgres_data
    values = { ids = ["snap-00000000000000003", "snap-00000000000000002"] }
  }

  assert {
    condition = (
      data.aws_ebs_snapshot_ids.postgres_data[0].ids[0] == "snap-00000000000000003" &&
      aws_ebs_volume.postgres_data[0].snapshot_id == "snap-00000000000000002"
    )
    error_message = "A newer snapshot must not replace the volume in use."
  }
}
