mock_provider "aws" {
  mock_data "aws_ecr_repository" {
    defaults = {
      arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/postgres"
      repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/postgres"
    }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/was-abcdef" }
  }
}

variables {
  name                          = "aiops"
  region                        = "ap-northeast-2"
  data_subnet_id                = "subnet-0123456789abcdef0"
  data_subnet_availability_zone = "ap-northeast-2a"
  postgres_security_group_id    = "sg-00000000000000001"
  pgbouncer_security_group_id   = "sg-00000000000000002"
}

run "storage_disabled_without_images" {
  command = plan

  module {
    source = "../modules/storage"
  }

  assert {
    condition = (
      length(aws_instance.postgres) == 0 && length(aws_instance.pgbouncer) == 0 &&
      length(aws_ebs_volume.postgres_data) == 0 &&
      length(aws_volume_attachment.postgres_data) == 0 &&
      length(aws_iam_role.storage) == 0 && length(terraform_data.ready) == 0 &&
      length(data.aws_ecr_image.storage) == 0 &&
      output.pgbouncer_endpoint == null && output.postgres_data_volume_id == null
    )
    error_message = "No storage resources or image lookups should be planned before the two image digests are supplied."
  }
}

run "private_data_hosts_from_images" {
  command = plan

  module {
    source = "../modules/storage"
  }

  variables {
    images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    postgres_data_volume_size_gib = 30
  }

  assert {
    condition = (
      length(aws_instance.postgres) == 1 && length(aws_instance.pgbouncer) == 1 &&
      alltrue([
        for host in [aws_instance.postgres[0], aws_instance.pgbouncer[0]] :
        host.subnet_id == var.data_subnet_id && host.instance_type == "t3.micro" &&
        !host.associate_public_ip_address && one(host.metadata_options).http_tokens == "required" &&
        host.user_data_replace_on_change && one(host.root_block_device).encrypted
      ]) &&
      aws_instance.postgres[0].vpc_security_group_ids == toset([var.postgres_security_group_id]) &&
      aws_instance.pgbouncer[0].vpc_security_group_ids == toset([var.pgbouncer_security_group_id])
    )
    error_message = "Both data hosts must be private, require IMDSv2 and use their own Common security group in the primary data subnet."
  }

  assert {
    condition = (
      toset([for image in data.aws_ecr_image.storage : image.repository_name]) == toset(["tripadvisor/postgres", "tripadvisor/pgbouncer"]) &&
      data.aws_ecr_image.storage["postgres"].image_digest == var.images.postgres &&
      data.aws_ecr_image.storage["pgbouncer"].image_digest == var.images.pgbouncer
    )
    error_message = "Plan must look up each published image by its reviewed digest in the fixed TripAdvisor repositories."
  }

  assert {
    condition = (
      aws_iam_role.storage[0].name_prefix == "aiops-storage-" &&
      aws_iam_instance_profile.storage[0].name_prefix == "aiops-storage-" &&
      one(jsondecode(aws_iam_role.storage[0].assume_role_policy).Statement).Principal.Service == "ec2.amazonaws.com" &&
      length(jsondecode(aws_iam_role_policy.storage[0].policy).Statement) == 3 &&
      alltrue([for statement in jsondecode(aws_iam_role_policy.storage[0].policy).Statement : statement.Effect == "Allow"]) &&
      toset(flatten([for statement in jsondecode(aws_iam_role_policy.storage[0].policy).Statement : statement.Action])) == toset([
        "secretsmanager:GetSecretValue", "ecr:GetAuthorizationToken",
        "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability",
      ]) &&
      jsondecode(aws_iam_role_policy.storage[0].policy).Statement[0].Resource == data.aws_secretsmanager_secret.was[0].arn &&
      data.aws_secretsmanager_secret.was[0].name == "aiops/was"
    )
    error_message = "The storage role must only read the WAS secret and pull the two images."
  }

  assert {
    condition = (
      length(aws_ebs_volume.postgres_data) == 1 &&
      one(aws_ebs_volume.postgres_data).encrypted &&
      one(aws_ebs_volume.postgres_data).final_snapshot &&
      one(aws_ebs_volume.postgres_data).availability_zone == var.data_subnet_availability_zone &&
      one(aws_ebs_volume.postgres_data).size == var.postgres_data_volume_size_gib &&
      length(aws_volume_attachment.postgres_data) == 1 &&
      one(aws_volume_attachment.postgres_data).stop_instance_before_detaching &&
      toset(keys(terraform_data.ready)) == toset(["postgres", "pgbouncer"]) &&
      output.pgbouncer_endpoint.port == 6432 && output.postgres_endpoint.port == 5432
    )
    error_message = "PostgreSQL must have a separate encrypted volume that snapshots on deletion, one readiness gate per host, and private endpoints on the Common ports."
  }
}

run "reject_image_tags" {
  command = plan

  module {
    source = "../modules/storage"
  }

  variables {
    images = {
      postgres  = "latest"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
  }

  expect_failures = [var.images]
}
