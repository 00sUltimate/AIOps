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
      length(data.aws_secretsmanager_secret.data) == 0 &&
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

  override_data {
    target = data.aws_secretsmanager_secret.data[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef" }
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
      jsondecode(aws_iam_role_policy.storage[0].policy).Statement[0].Resource == [
        "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/was-abcdef",
        "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef",
      ] &&
      data.aws_secretsmanager_secret.was[0].name == "aiops/was" &&
      data.aws_secretsmanager_secret.data[0].name == "aiops/data"
    )
    error_message = "The storage role must only read the WAS and data secrets and pull the two images."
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

  assert {
    condition = (
      aws_instance.postgres[0].tags == tomap({ Name = "aiops-postgres" }) &&
      aws_instance.pgbouncer[0].tags == tomap({ Name = "aiops-pgbouncer" })
    )
    error_message = "Hosts without exporters must not be tagged as metrics targets."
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

# user data는 볼륨 ID와 사설 주소 때문에 plan에서 미정이라, 모듈의 local.bootstrap에 고정 값을 더해 같은 템플릿을 렌더한다.
# 각 EC2에 넘기는 role · image · exporters 인자 자체는 이 방법으로 단언할 수 없다.
run "postgres_boot_script" {
  command = plan

  module {
    source = "../modules/storage"
  }

  override_data {
    target = data.aws_secretsmanager_secret.data[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef" }
  }

  variables {
    images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    exporter_images = {
      node      = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      postgres  = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      pgbouncer = null
    }
  }

  assert {
    condition = (
      local.bootstrap.secret_arn == "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/was-abcdef" &&
      local.bootstrap.data_secret_arn == "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef"
    )
    error_message = "The boot script must read the app account from the WAS secret and the fixed passwords from the data secret."
  }

  assert {
    condition = (
      toset(keys(local.exporters["postgres"])) == toset(["node", "postgres"]) &&
      toset(keys(local.exporters["pgbouncer"])) == toset(["node"]) &&
      strcontains(local.exporters["postgres"]["node"], " prom/node-exporter@${var.exporter_images["node"]} ") &&
      endswith(local.exporters["postgres"]["postgres"], " quay.io/prometheuscommunity/postgres-exporter@${var.exporter_images["postgres"]}")
    )
    error_message = "Each host must run the node exporter and its own database exporter by digest, and skip an exporter whose digest is null."
  }

  assert {
    condition = (
      aws_instance.postgres[0].tags == tomap({ Name = "aiops-postgres", MetricsRole = "postgres", MetricsTargets = "node:9100 postgres:9187" }) &&
      aws_instance.pgbouncer[0].tags == tomap({ Name = "aiops-pgbouncer", MetricsRole = "pgbouncer", MetricsTargets = "node:9100" }) &&
      !contains(keys(aws_ebs_volume.postgres_data[0].tags), "MetricsRole")
    )
    error_message = "Each instance, and not its volume, must be tagged with its role and the job and port of only the exporters it runs."
  }

  # 여러 줄짜리 문자열은 그 줄이 어느 유닛 · 어느 순서에 있는지까지 묶어 단언한다.
  assert {
    condition = alltrue([
      for text in [
        "<(read_secret '${local.bootstrap.data_secret_arn}')",
        "SET log_statement = 'none';\nSET log_min_duration_statement = -1;\nSET log_min_error_statement = 'panic';\n",
        "\nALTER ROLE :\"repl_user\" WITH PASSWORD :'repl_pw';\n",
        "\nALTER ROLE :\"mon_user\" WITH PASSWORD :'mon_pw';\n",
        "After=aiops-postgres.service\nPartOf=aiops-postgres.service\nStartLimitIntervalSec=0\n\n[Service]\nType=oneshot\n",
        "[Install]\nWantedBy=aiops-postgres.service\n",
        "\nsystemctl enable aiops-postgres-accounts.service\n",
        "phase=accounts\nretry systemctl start aiops-postgres-accounts.service\nmark READY\n",
        "After=aiops-postgres.service\nPartOf=aiops-postgres.service\nStartLimitIntervalSec=0\n\n[Service]\nExecStartPre=-/usr/bin/docker rm -f postgres-exporter\n",
        "[Install]\nWantedBy=multi-user.target\nUNIT\ncat >/etc/systemd/system/aiops-postgres-exporter.service",
        "[Install]\nWantedBy=multi-user.target\n# PartOf는 시작을 전파하지 않는다. DB 서비스를 멈췄다가 다시 시작해도 돌아오게 한다.\nWantedBy=aiops-postgres.service\nUNIT\n",
        "\nsystemctl enable --now aiops-node-exporter.service\n",
        "\nsystemctl enable --now aiops-postgres-exporter.service\n",
        ] : strcontains(templatefile("../modules/storage/bootstrap.sh.tftpl", merge(local.bootstrap, {
          role          = "postgres"
          image         = local.images["postgres"]
          volume_serial = "vol0"
          postgres_host = ""
          exporters     = local.exporters["postgres"]
      })), text)
    ])
    error_message = "The PostgreSQL host must apply both account passwords on every database start without logging them, gate READY on that, and tie its exporter to the database."
  }

  assert {
    condition = can(regex("mark READY\n[^\n]*\n[^\n]*\ntrap - EXIT\n(.|\n)*docker run --rm --name node-exporter ", templatefile("../modules/storage/bootstrap.sh.tftpl", merge(local.bootstrap, {
      role          = "postgres"
      image         = local.images["postgres"]
      volume_serial = "vol0"
      postgres_host = ""
      exporters     = local.exporters["postgres"]
    }))))
    error_message = "Exporters must start after READY with the FAIL trap cleared, so they cannot fail the gate."
  }
}

run "pgbouncer_boot_script" {
  command = plan

  module {
    source = "../modules/storage"
  }

  override_data {
    target = data.aws_secretsmanager_secret.data[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef" }
  }

  variables {
    images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    exporter_images = {
      pgbouncer = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
  }

  assert {
    condition = alltrue([
      for check in [
        ["After=aiops-pgbouncer.service\nPartOf=aiops-pgbouncer.service\nStartLimitIntervalSec=0\n\n[Service]\nExecStartPre=-/usr/bin/docker rm -f pgbouncer-exporter\n", true],
        ["[Install]\nWantedBy=multi-user.target\n# PartOf는 시작을 전파하지 않는다. DB 서비스를 멈췄다가 다시 시작해도 돌아오게 한다.\nWantedBy=aiops-pgbouncer.service\nUNIT\n", true],
        ["mark READY\n", true],
        ["\ntrap - EXIT\n", true],
        ["aiops-postgres-accounts", false],
        ["ALTER ROLE", false],
        [local.bootstrap.data_secret_arn, false],
        ] : strcontains(templatefile("../modules/storage/bootstrap.sh.tftpl", merge(local.bootstrap, {
          role          = "pgbouncer"
          image         = local.images["pgbouncer"]
          volume_serial = ""
          postgres_host = "10.42.32.10"
          exporters     = local.exporters["pgbouncer"]
      })), check[0]) == check[1]
    ])
    error_message = "The PgBouncer host must tie its exporter to PgBouncer and never touch the PostgreSQL accounts or the data secret."
  }

  assert {
    condition = (
      aws_instance.postgres[0].tags == tomap({ Name = "aiops-postgres" }) &&
      aws_instance.pgbouncer[0].tags == tomap({ Name = "aiops-pgbouncer", MetricsRole = "pgbouncer", MetricsTargets = "pgbouncer:9127" })
    )
    error_message = "Only the host that runs an exporter may be tagged as a metrics target."
  }
}

run "exporters_disabled_by_default" {
  command = plan

  module {
    source = "../modules/storage"
  }

  assert {
    condition     = length(local.exporters["postgres"]) == 0 && length(local.exporters["pgbouncer"]) == 0
    error_message = "No exporter may be planned without a digest."
  }
}

# 수집기가 없는 두 호스트의 user data가 한 바이트라도 바뀌면 운영 중인 PostgreSQL · PgBouncer EC2가 교체된다.
# 교체를 의도한 변경이면 해시를 새 값으로 고친다.
# 볼륨 ID와 사설 주소를 고정해 모의 apply로 확인한다. target이 준비 게이트를 빼므로 local-exec는 실행되지 않는다.
run "user_data_without_exporters_is_pinned" {
  command = apply

  module {
    source = "../modules/storage"
  }

  plan_options {
    target = [aws_instance.pgbouncer]
  }

  override_data {
    target = data.aws_secretsmanager_secret.data[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef" }
  }

  override_resource {
    target = aws_ebs_volume.postgres_data
    values = { id = "vol-0123456789abcdef0" }
  }

  override_resource {
    target = aws_instance.postgres
    values = { private_ip = "10.42.32.10" }
  }

  variables {
    images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
  }

  assert {
    condition     = sha256(aws_instance.postgres[0].user_data) == "079640a8884efa0c6418b4d282a520f9790b796e09f3e4897e72e0146ca8bb57"
    error_message = "The user data of a PostgreSQL host without exporters changed, which replaces the running host."
  }

  assert {
    condition     = sha256(aws_instance.pgbouncer[0].user_data) == "99db35016e1094bf18e462f2b07b43ebf978f6ac1bc1c302fff17127ba559a6c"
    error_message = "The user data of a PgBouncer host without exporters changed, which replaces the running host."
  }
}

run "reject_exporter_image_tag" {
  command = plan

  module {
    source = "../modules/storage"
  }

  variables {
    exporter_images = { node = "latest" }
  }

  expect_failures = [var.exporter_images]
}

run "reject_unknown_exporter" {
  command = plan

  module {
    source = "../modules/storage"
  }

  variables {
    exporter_images = { redis = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }

  expect_failures = [var.exporter_images]
}

run "cadvisor_tags_both_hosts" {
  command = plan

  module {
    source = "../modules/storage"
  }

  variables {
    images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    cadvisor = {
      cadvisor = {
        image   = "gcr.io/cadvisor/cadvisor@sha256:5555555555555555555555555555555555555555555555555555555555555555"
        port    = 9101
        options = ""
        args    = "--port=9101"
      }
    }
  }

  assert {
    condition = (
      aws_instance.postgres[0].tags == tomap({ Name = "aiops-postgres", MetricsRole = "postgres", MetricsTargets = "cadvisor:9101" }) &&
      aws_instance.pgbouncer[0].tags == tomap({ Name = "aiops-pgbouncer", MetricsRole = "pgbouncer", MetricsTargets = "cadvisor:9101" })
    )
    error_message = "Both storage hosts must be tagged as cAdvisor targets."
  }
}
