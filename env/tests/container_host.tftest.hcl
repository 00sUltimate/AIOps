mock_provider "aws" {
  mock_data "aws_ecr_repository" {
    defaults = {
      arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/redis"
      repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/redis"
    }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef" }
  }
}

variables {
  name              = "redis"
  region            = "ap-northeast-2"
  subnet_id         = "subnet-0123456789abcdef0"
  security_group_id = "sg-00000000000000003"
  instance_type     = "t3.micro"
  image = {
    repository = "tripadvisor/redis"
    digest     = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
  }
  environment     = { REDIS_MAXMEMORY = "256mb" }
  secret_name     = "aiops/data"
  secret_env      = { REDIS_PASSWORD = "REDIS_PASSWORD" }
  ready_command   = "true"
  boot_generation = 3
}

run "private_host_from_image" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  assert {
    condition = (
      aws_instance.this.subnet_id == var.subnet_id && aws_instance.this.instance_type == "t3.micro" &&
      !aws_instance.this.associate_public_ip_address &&
      aws_instance.this.vpc_security_group_ids == toset([var.security_group_id]) &&
      one(aws_instance.this.metadata_options).http_tokens == "required" &&
      aws_instance.this.user_data_replace_on_change && one(aws_instance.this.root_block_device).encrypted &&
      aws_instance.this.iam_instance_profile == "aiops-host-redis" &&
      aws_instance.this.tags.Name == "aiops-host-redis"
    )
    error_message = "The host must be private, require IMDSv2 and use the supplied subnet and security group."
  }

  # 게이트가 이 인스턴스에 묶였는지 (triggers_replace == id) 는 plan 에서 둘 다 미정이라 단언할 수 없다.
  assert {
    condition = (
      !strcontains(aws_instance.this.user_data, "\r") &&
      strcontains(aws_instance.this.user_data, "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/redis@${var.image.digest}") &&
      strcontains(aws_instance.this.user_data, "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef") &&
      strcontains(aws_instance.this.user_data, "AIOPS-STORAGE redis ") &&
      strcontains(aws_instance.this.user_data, "# boot generation 3\n") &&
      strcontains(aws_instance.this.user_data, "ready() { true; }")
    )
    error_message = "The user data must carry the boot generation and ready command, pull the image by digest, read the secret by ARN and print the readiness line the gate waits for."
  }

  assert {
    condition = (
      data.aws_ecr_image.this.repository_name == "tripadvisor/redis" &&
      data.aws_ecr_image.this.image_digest == var.image.digest &&
      data.aws_secretsmanager_secret.this[0].name == "aiops/data"
    )
    error_message = "Plan must look up the published image by its reviewed digest and the named secret."
  }

  assert {
    condition = (
      aws_iam_role.this.name == "aiops-host-redis" &&
      aws_iam_instance_profile.this.name == "aiops-host-redis" &&
      one(jsondecode(aws_iam_role.this.assume_role_policy).Statement).Principal.Service == "ec2.amazonaws.com" &&
      length(jsondecode(aws_iam_role_policy.this.policy).Statement) == 3 &&
      alltrue([for statement in jsondecode(aws_iam_role_policy.this.policy).Statement : statement.Effect == "Allow"]) &&
      toset(flatten([for statement in jsondecode(aws_iam_role_policy.this.policy).Statement : statement.Action])) == toset([
        "secretsmanager:GetSecretValue", "ecr:GetAuthorizationToken",
        "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability",
      ]) &&
      jsondecode(aws_iam_role_policy.this.policy).Statement[0].Resource == data.aws_secretsmanager_secret.this[0].arn &&
      jsondecode(aws_iam_role_policy.this.policy).Statement[2].Resource == data.aws_ecr_repository.this.arn
    )
    error_message = "The host role must only read its secret and pull its own image."
  }
}

run "reject_image_tag" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    image = {
      repository = "tripadvisor/redis"
      digest     = "latest"
    }
  }

  expect_failures = [var.image]
}

run "reject_multiline_environment" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    environment = { REDIS_MAXMEMORY = "256mb\nrequirepass x" }
  }

  expect_failures = [var.environment]
}

run "host_without_secret" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    secret_name = null
    secret_env  = {}
  }

  assert {
    condition = (
      length(data.aws_secretsmanager_secret.this) == 0 &&
      !strcontains(aws_instance.this.user_data, "secretsmanager") &&
      strcontains(aws_instance.this.user_data, "echo '{}' |\n  python3 /opt/aiops-host/env_file.py") &&
      strcontains(aws_instance.this.user_data, "{\"environment\":{\"REDIS_MAXMEMORY\":\"256mb\"},\"secret_env\":{}}") &&
      toset(flatten([for statement in jsondecode(aws_iam_role_policy.this.policy).Statement : statement.Action])) == toset([
        "ecr:GetAuthorizationToken", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability",
      ])
    )
    error_message = "Without a secret the host must neither look one up nor be allowed to read any, and still write its plain environment."
  }
}

run "reject_secret_env_without_secret" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    secret_name = null
  }

  expect_failures = [var.secret_env]
}

run "host_without_volume_or_interface" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  assert {
    condition = (
      length(aws_ebs_volume.data) == 0 && length(aws_volume_attachment.data) == 0 && length(aws_network_interface.this) == 0 && output.data_volume_id == null &&
      !strcontains(aws_instance.this.user_data, "/srv/") && !strcontains(aws_instance.this.user_data, "--mount") &&
      strcontains(aws_instance.this.user_data, "ExecStop=/usr/bin/docker stop -t 30 redis\nRestart=always\n")
    )
    error_message = "Without a data volume and secret files the host must plan no volume or separate interface, mount nothing and keep the 30 second stop timeout."
  }
}

# user data는 볼륨 ID 때문에 plan에서 미정이라, 모듈의 local.bootstrap에 고정 값을 더해 같은 템플릿을 렌더한다.
# 볼륨 ID가 실제로 넘어가는지는 아래 volume_and_interface_wiring이 확인한다.
run "data_volume_and_secret_files" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    secret_files = { "/run/secrets/keyfile" = "KEYFILE" }
    data_volume  = { size_gib = 30, availability_zone = "ap-northeast-2a", container_path = "/data/db" }
    stop_timeout = 40
  }

  assert {
    condition = (
      length(aws_ebs_volume.data) == 1 && length(aws_volume_attachment.data) == 1 &&
      one(aws_ebs_volume.data).encrypted && one(aws_ebs_volume.data).final_snapshot &&
      one(aws_ebs_volume.data).type == "gp3" && one(aws_ebs_volume.data).size == 30 &&
      one(aws_ebs_volume.data).availability_zone == "ap-northeast-2a" &&
      one(aws_volume_attachment.data).stop_instance_before_detaching
    )
    error_message = "The data volume must be separate from the host, encrypted, snapshot on deletion and detach only from a stopped host."
  }

  # 여러 줄짜리 문자열은 순서까지 묶어 단언한다.
  assert {
    condition = alltrue([
      for text in [
        "device=/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_vol0\n",
        "if [ \"$probe\" -eq 2 ]; then\n  mkfs.xfs \"$device\"\nelif [ \"$probe\" -ne 0 ]; then\n  false\nfi\n",
        "|| echo \"UUID=$uuid /srv/redis xfs defaults,nofail 0 0\" >>/etc/fstab\n",
        "mountpoint -q /srv/redis\n# 마운트 뒤에만 만들어 루트 디스크 초기화를 막는다.\ninstall -d -m 0700 /srv/redis/data\n",
        "RequiresMountsFor=/srv/redis\nStartLimitIntervalSec=0\n\n[Service]\nExecStartPre=/usr/bin/mountpoint -q /srv/redis\nExecStartPre=/usr/local/sbin/aiops-host-env\n",
        "\"secret_env\":{\"KEYFILE\":\"KEYFILE\",\"REDIS_PASSWORD\":\"REDIS_PASSWORD\"}",
        "sed -n 's/^KEYFILE=//p' /run/aiops-host/redis.env.tmp >/run/aiops-host/redis-KEYFILE\nsed -i '/^KEYFILE=/d' /run/aiops-host/redis.env.tmp\nmv /run/aiops-host/redis.env.tmp /run/aiops-host/redis.env\n",
        "--env-file /run/aiops-host/redis.env --mount type=bind,src=/srv/redis/data,dst=/data/db --mount type=bind,src=/run/aiops-host/redis-KEYFILE,dst=/run/secrets/keyfile,readonly 123456789012.dkr.ecr",
        "ExecStop=/usr/bin/docker stop -t 40 redis\nTimeoutStopSec=90\n",
      ] : strcontains(templatefile("../modules/container_host/bootstrap.sh.tftpl", merge(local.bootstrap, { volume_serial = "vol0" })), text)
    ])
    error_message = "The boot script must mount the volume before the container, never format a disk it cannot read, hand secret files over as files only and use the stop timeout."
  }
}

# plan에서 미정인 값 (인터페이스 ID · 사설 주소 · 비운 인자) 은 아래 volume_and_interface_wiring이 확인한다.
run "stable_address" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    stable_address = true
  }

  assert {
    condition = (
      length(aws_network_interface.this) == 1 &&
      one(aws_network_interface.this).subnet_id == var.subnet_id &&
      one(aws_network_interface.this).security_groups == toset([var.security_group_id]) &&
      length(aws_instance.this.network_interface) == 1 &&
      one(aws_instance.this.network_interface).device_index == 0 &&
      !one(aws_instance.this.network_interface).delete_on_termination &&
      output.wiring.subnet_id == var.subnet_id && output.wiring.security_group_ids == toset([var.security_group_id])
    )
    error_message = "A stable address must come from a separate interface in the supplied subnet and security group that is the primary interface of the host and outlives it."
  }
}

# plan에서 미정인 ID를 고정해 모의 apply로 배선을 확인한다. target이 준비 게이트를 빼므로 local-exec는 실행되지 않는다.
# 그래서 게이트가 볼륨 연결을 기다리는지 (depends_on) 는 단언할 수 없다.
run "volume_and_interface_wiring" {
  command = apply

  module {
    source = "../modules/container_host"
  }

  plan_options {
    target = [aws_volume_attachment.data]
  }

  variables {
    stable_address = true
    data_volume    = { size_gib = 30, availability_zone = "ap-northeast-2a", container_path = "/data/db" }
  }

  override_resource {
    target = aws_ebs_volume.data
    values = { id = "vol-0123456789abcdef0" }
  }

  override_resource {
    target = aws_network_interface.this
    values = { id = "eni-0123456789abcdef0", private_ip = "10.42.32.50" }
  }

  # 설정이 비운 인자에만 이 값이 들어간다. 설정에 남아 있으면 그 값이 보여 아래 단언이 실패한다.
  # 실제 AWS에서는 남은 인자가 첫 생성의 plan을 통과하고 apply의 인스턴스 단계에서 실패한다.
  override_resource {
    target = aws_instance.this
    values = {
      id                          = "i-0123456789abcdef0"
      private_ip                  = "10.42.32.99"
      subnet_id                   = "subnet-unset"
      vpc_security_group_ids      = ["sg-unset"]
      associate_public_ip_address = true
    }
  }

  assert {
    condition = (
      strcontains(aws_instance.this.user_data, "device=/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_vol0123456789abcdef0\n") &&
      aws_volume_attachment.data[0].volume_id == "vol-0123456789abcdef0" &&
      aws_volume_attachment.data[0].instance_id == "i-0123456789abcdef0"
    )
    error_message = "The boot script must look for the same volume that is attached to the host."
  }

  assert {
    condition = (
      one(aws_instance.this.network_interface).network_interface_id == "eni-0123456789abcdef0" &&
      aws_instance.this.subnet_id == "subnet-unset" &&
      aws_instance.this.vpc_security_group_ids == toset(["sg-unset"]) &&
      aws_instance.this.associate_public_ip_address
    )
    error_message = "A host with a stable address must use the separate interface and leave the subnet, security group and public address arguments to it."
  }

  assert {
    condition     = output.private_ip == "10.42.32.50" && output.data_volume_id == "vol-0123456789abcdef0"
    error_message = "The outputs must give the address of the separate interface and the data volume."
  }
}

run "reject_secret_files_without_secret" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    secret_name  = null
    secret_env   = {}
    secret_files = { "/run/secrets/keyfile" = "KEYFILE" }
  }

  expect_failures = [var.secret_files]
}

run "reject_secret_file_also_in_environment" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    secret_files = { "/run/secrets/password" = "REDIS_PASSWORD" }
  }

  expect_failures = [var.secret_files]
}

run "reject_stop_timeout_above_systemd_limit" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    stop_timeout = 90
  }

  expect_failures = [var.stop_timeout]
}

run "reject_empty_data_volume" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    data_volume = { size_gib = 0, availability_zone = "ap-northeast-2a", container_path = "/data/db" }
  }

  expect_failures = [var.data_volume]
}
