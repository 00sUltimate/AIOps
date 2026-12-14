mock_provider "aws" {}

variables {
  name                          = "aiops"
  data_subnet_id                = "subnet-0123456789abcdef0"
  data_subnet_availability_zone = "ap-northeast-2a"
  postgres_security_group_id    = "sg-00000000000000001"
  pgbouncer_security_group_id   = "sg-00000000000000002"
}

run "storage_disabled_without_amis" {
  command = plan

  module {
    source = "../modules/storage"
  }

  assert {
    condition = (
      length(aws_instance.data) == 0 &&
      length(aws_ebs_volume.postgres_data) == 0 &&
      length(aws_volume_attachment.postgres_data) == 0 &&
      output.pgbouncer_endpoint == null && output.postgres_data_volume_id == null
    )
    error_message = "No storage resources should be planned before the two prepared AMIs are supplied."
  }
}

run "private_data_hosts_with_separate_volume" {
  command = plan

  module {
    source = "../modules/storage"
  }

  variables {
    ami_ids = {
      postgres  = "ami-00000000000000001"
      pgbouncer = "ami-00000000000000002"
    }
    postgres_data_volume_size_gib = 30
  }

  assert {
    condition = (
      toset(keys(aws_instance.data)) == toset(["postgres", "pgbouncer"]) &&
      alltrue([
        for role, host in aws_instance.data :
        host.subnet_id == var.data_subnet_id && host.ami == var.ami_ids[role] &&
        !host.associate_public_ip_address && one(host.metadata_options).http_tokens == "required"
      ]) &&
      aws_instance.data["postgres"].vpc_security_group_ids == toset([var.postgres_security_group_id]) &&
      aws_instance.data["pgbouncer"].vpc_security_group_ids == toset([var.pgbouncer_security_group_id])
    )
    error_message = "Both data hosts must be private and use their own Common security group in the primary data subnet."
  }

  assert {
    condition = (
      length(aws_ebs_volume.postgres_data) == 1 &&
      one(aws_ebs_volume.postgres_data).encrypted &&
      one(aws_ebs_volume.postgres_data).availability_zone == var.data_subnet_availability_zone &&
      one(aws_ebs_volume.postgres_data).size == var.postgres_data_volume_size_gib &&
      length(aws_volume_attachment.postgres_data) == 1 &&
      one(aws_volume_attachment.postgres_data).stop_instance_before_detaching &&
      output.pgbouncer_endpoint.port == 6432 && output.postgres_endpoint.port == 5432
    )
    error_message = "PostgreSQL must have a separate encrypted volume in the data subnet's AZ, and the private endpoints must use the Common ports."
  }
}
