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
      aws_instance.this[0].subnet_id == var.subnet_id && aws_instance.this[0].instance_type == "t3.micro" &&
      !aws_instance.this[0].associate_public_ip_address &&
      aws_instance.this[0].vpc_security_group_ids == toset([var.security_group_id]) &&
      one(aws_instance.this[0].metadata_options).http_tokens == "required" &&
      aws_instance.this[0].user_data_replace_on_change && one(aws_instance.this[0].root_block_device).encrypted &&
      aws_instance.this[0].iam_instance_profile == "aiops-host-redis" &&
      aws_instance.this[0].tags.Name == "aiops-host-redis"
    )
    error_message = "The host must be private, require IMDSv2 and use the supplied subnet and security group."
  }

  # 게이트가 이 인스턴스에 묶였는지 (triggers_replace == id) 는 plan 에서 둘 다 미정이라 단언할 수 없다.
  assert {
    condition = (
      !strcontains(aws_instance.this[0].user_data, "\r") &&
      strcontains(aws_instance.this[0].user_data, "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/redis@${var.image.digest}") &&
      strcontains(aws_instance.this[0].user_data, "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/data-abcdef") &&
      strcontains(aws_instance.this[0].user_data, "AIOPS-STORAGE redis ") &&
      strcontains(aws_instance.this[0].user_data, "# boot generation 3\n") &&
      strcontains(aws_instance.this[0].user_data, "ready() { true; }")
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
      !strcontains(aws_instance.this[0].user_data, "secretsmanager") &&
      strcontains(aws_instance.this[0].user_data, "echo '{}' |\n  python3 /opt/aiops-host/env_file.py") &&
      strcontains(aws_instance.this[0].user_data, "{\"environment\":{\"REDIS_MAXMEMORY\":\"256mb\"},\"secret_env\":{}}") &&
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

# 수집기가 없는 호스트의 user data가 한 바이트라도 바뀌면 운영 중인 Redis · Nginx · MongoDB EC2가 교체된다.
# 교체를 의도한 변경이면 해시를 새 값으로 고친다.
run "user_data_without_exporters_is_pinned" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  assert {
    condition     = sha256(aws_instance.this[0].user_data) == "b5278b73ed8393dd4ea02e4cd79fd71931bdde515a8fd707f8beb17bcb12247e"
    error_message = "The user data of a host without exporters changed, which replaces every running host."
  }

  assert {
    condition     = aws_instance.this[0].tags == tomap({ Name = "aiops-host-redis" })
    error_message = "A host without exporters must not be tagged as a metrics target."
  }

  assert {
    condition = (
      length(aws_instance.this) == 1 && length(terraform_data.ready) == 1 &&
      length(aws_launch_template.this) == 0 && length(aws_autoscaling_group.this) == 0 && length(data.aws_subnet.standby) == 0 &&
      output.asg_name == null && output.stable_ip == null
    )
    error_message = "Without standby the host must stay one gated on-demand instance, with no Spot launch template, group or separate interface."
  }
}

run "host_without_volume_or_interface" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  assert {
    condition = (
      length(aws_ebs_volume.data) == 0 && length(aws_volume_attachment.data) == 0 && length(aws_network_interface.this) == 0 && output.data_volume_id == null &&
      !strcontains(aws_instance.this[0].user_data, "/srv/") && !strcontains(aws_instance.this[0].user_data, "--mount") &&
      strcontains(aws_instance.this[0].user_data, "ExecStop=/usr/bin/docker stop -t 30 redis\nRestart=always\n")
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

  assert {
    condition     = sha256(replace(templatefile("../modules/container_host/bootstrap.sh.tftpl", merge(local.bootstrap, { volume_serial = "vol0" })), "\r\n", "\n")) == "ed022f1ee2bb23cb6ad83c4ceaac779ec3e57e95b286bdef0e6c5a031e15b7f5"
    error_message = "The user data of a host with a data volume and secret files but no exporters changed, which replaces every running host."
  }
}

# 부팅 스크립트의 READY 뒤 전체를 비교해 수집기가 준비 게이트를 막을 수 없는 자리에 있고 유닛의 모든 줄이 맞는지 확인한다.
run "exporters_beside_container" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    tags       = { Project = "test" }
    secret_env = { REDIS_PASSWORD = "REDIS_PASSWORD", MONITOR_USER = "SECRET_KEY_OF_USER" }
    exporters = {
      node = {
        image   = "prom/node-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111"
        port    = 9100
        options = "--pid host --volume /:/host:ro,rslave"
        args    = "--path.rootfs=/host"
      }
      redis = {
        image   = "oliver006/redis_exporter@sha256:2222222222222222222222222222222222222222222222222222222222222222"
        port    = 9121
        options = "--env REDIS_ADDR=redis://127.0.0.1:6379"
        env     = { EXPORTER_PASSWORD = "REDIS_PASSWORD", EXPORTER_USER = "MONITOR_USER" }
      }
    }
  }

  assert {
    condition     = split("\nready\nmark READY\n", aws_instance.this[0].user_data)[1] == <<-EOT

      # 수집기는 부가 기능이라 여기부터의 실패는 FAIL로 남기지 않는다. 이미지 pull도 유닛이 재시도한다.
      trap - EXIT
      cat >/etc/systemd/system/aiops-node-exporter.service <<'UNIT'
      [Unit]
      Description=node exporter container
      Requires=docker.service
      After=docker.service network-online.target
      Wants=network-online.target
      StartLimitIntervalSec=0

      [Service]
      ExecStartPre=-/usr/bin/docker rm -f node-exporter
      ExecStart=/usr/bin/docker run --rm --name node-exporter --network host --memory 128m --read-only --cap-drop ALL --security-opt no-new-privileges --pid host --volume /:/host:ro,rslave prom/node-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111 --path.rootfs=/host
      ExecStop=/usr/bin/docker stop node-exporter
      # 본체 재시작이 수집기 종료를 기다리므로 상한을 둔다.
      TimeoutStopSec=10
      Restart=always
      RestartSec=30

      [Install]
      WantedBy=multi-user.target
      UNIT
      cat >/etc/systemd/system/aiops-redis-exporter.service <<'UNIT'
      [Unit]
      Description=redis exporter container
      Requires=docker.service
      After=docker.service network-online.target
      Wants=network-online.target
      # 본체 컨테이너가 다시 뜨면 env 파일도 새로 쓰이므로 함께 재시작한다.
      After=aiops-redis.service
      PartOf=aiops-redis.service
      StartLimitIntervalSec=0

      [Service]
      ExecStartPre=-/usr/bin/docker rm -f redis-exporter
      ExecStart=/usr/bin/docker run --rm --name redis-exporter --network host --memory 128m --read-only --cap-drop ALL --security-opt no-new-privileges --env-file /run/aiops-host/redis-exporter.env --env REDIS_ADDR=redis://127.0.0.1:6379 oliver006/redis_exporter@sha256:2222222222222222222222222222222222222222222222222222222222222222
      ExecStop=/usr/bin/docker stop redis-exporter
      # 본체 재시작이 수집기 종료를 기다리므로 상한을 둔다.
      TimeoutStopSec=10
      Restart=always
      RestartSec=30

      [Install]
      WantedBy=multi-user.target
      # PartOf는 시작을 전파하지 않는다. 본체를 멈췄다가 다시 시작해도 돌아오게 한다.
      WantedBy=aiops-redis.service
      UNIT
      systemctl daemon-reload
      systemctl enable --now aiops-node-exporter.service
      systemctl enable --now aiops-redis-exporter.service
    EOT
    error_message = "Exporters must start after READY with the FAIL trap cleared, run by digest with their own options, and only the one named like the host may follow its container."
  }

  assert {
    condition = strcontains(aws_instance.this[0].user_data, <<-EOT
        python3 /opt/aiops-host/env_file.py /opt/aiops-host/config.json >/run/aiops-host/redis.env.tmp
      # 수집기에는 자기 변수만 넘긴다.
      {
        sed -n 's/^REDIS_PASSWORD=/EXPORTER_PASSWORD=/p' /run/aiops-host/redis.env.tmp
        sed -n 's/^MONITOR_USER=/EXPORTER_USER=/p' /run/aiops-host/redis.env.tmp
      } >/run/aiops-host/redis-exporter.env
      mv /run/aiops-host/redis.env.tmp /run/aiops-host/redis.env
    EOT
    )
    error_message = "Only the named secret variables may be handed to the exporter that asks for them, under its own names."
  }

  assert {
    condition     = aws_instance.this[0].tags == tomap({ Project = "test", Name = "aiops-host-redis", MetricsRole = "redis", MetricsTargets = "node:9100 redis:9121" })
    error_message = "The instance must be tagged with its role and the job and port of every exporter it runs."
  }
}

# 비밀이 없는 수집기에는 env 파일이 붙지 않고, 하나라도 있으면 붙는지 확인한다.
run "exporter_optional_fields" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    exporters = {
      nginx = {
        image = "nginx/nginx-prometheus-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111"
        port  = 9113
      }
      other = {
        image = "example/other@sha256:2222222222222222222222222222222222222222222222222222222222222222"
        port  = 9999
        env   = { PASSWORD = "REDIS_PASSWORD" }
      }
    }
  }

  assert {
    condition = (
      strcontains(aws_instance.this[0].user_data, "no-new-privileges nginx/nginx-prometheus-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111\n") &&
      strcontains(aws_instance.this[0].user_data, "no-new-privileges --env-file /run/aiops-host/other-exporter.env example/other@") &&
      !strcontains(aws_instance.this[0].user_data, "nginx-exporter.env") && !strcontains(aws_instance.this[0].user_data, "PartOf=") &&
      !strcontains(aws_instance.this[0].user_data, "WantedBy=aiops-")
    )
    error_message = "An exporter must get an env file only when it asks for a secret, and no tie to a container of another name."
  }
}

run "reject_exporter_secret_outside_secret_env" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    exporters = {
      redis = {
        image = "oliver006/redis_exporter@sha256:2222222222222222222222222222222222222222222222222222222222222222"
        port  = 9121
        env   = { REDIS_PASSWORD = "REDIS_PASWORD" }
      }
    }
  }

  expect_failures = [var.exporters]
}

run "reject_exporter_image_tag" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    exporters = { redis = { image = "oliver006/redis_exporter:v1.99.0", port = 9121 } }
  }

  expect_failures = [var.exporters]
}

run "reject_exporter_multiline_args" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    exporters = {
      redis = {
        image = "oliver006/redis_exporter@sha256:2222222222222222222222222222222222222222222222222222222222222222"
        port  = 9121
        args  = "--debug\nExecStartPost=/bin/true"
      }
    }
  }

  expect_failures = [var.exporters]
}

run "reject_exporter_variable_name" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    exporters = {
      redis = {
        image = "oliver006/redis_exporter@sha256:2222222222222222222222222222222222222222222222222222222222222222"
        port  = 9121
        env   = { "A/;B" = "REDIS_PASSWORD" }
      }
    }
  }

  expect_failures = [var.exporters]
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
      length(aws_instance.this[0].network_interface) == 1 &&
      one(aws_instance.this[0].network_interface).device_index == 0 &&
      !one(aws_instance.this[0].network_interface).delete_on_termination &&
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
    exporters      = { node = { image = "prom/node-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111", port = 9100 } }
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
      strcontains(aws_instance.this[0].user_data, "device=/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_vol0123456789abcdef0\n") &&
      aws_volume_attachment.data[0].volume_id == "vol-0123456789abcdef0" &&
      aws_volume_attachment.data[0].instance_id == "i-0123456789abcdef0"
    )
    error_message = "The boot script must look for the same volume that is attached to the host."
  }

  assert {
    condition = (
      one(aws_instance.this[0].network_interface).network_interface_id == "eni-0123456789abcdef0" &&
      aws_instance.this[0].subnet_id == "subnet-unset" &&
      aws_instance.this[0].vpc_security_group_ids == toset(["sg-unset"]) &&
      aws_instance.this[0].associate_public_ip_address
    )
    error_message = "A host with a stable address must use the separate interface and leave the subnet, security group and public address arguments to it."
  }

  assert {
    condition = (
      aws_instance.this[0].tags == tomap({ Name = "aiops-host-redis", MetricsRole = "redis", MetricsTargets = "node:9100" }) &&
      aws_ebs_volume.data[0].tags == tomap({ Name = "aiops-host-redis-data" }) &&
      aws_network_interface.this[0].tags == tomap({ Name = "aiops-host-redis" })
    )
    error_message = "Only the instance may be tagged as a metrics target, not its volume or interface."
  }

  # 비운 블록은 plan에서 미정이라 모의 apply에서 단언한다.
  assert {
    condition     = length(aws_instance.this[0].instance_market_options) == 0
    error_message = "A host without standby must stay on demand."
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

run "standby_group" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    name = "redis-replica"
    tags = { Project = "test" }
    standby = {
      metrics_role         = "redis"
      root_volume_size_gib = 20
    }
    exporters = {
      node = { image = "prom/node-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111", port = 9100 }
      redis = {
        image = "oliver006/redis_exporter@sha256:2222222222222222222222222222222222222222222222222222222222222222"
        port  = 9121
      }
    }
  }

  override_data {
    target = data.aws_subnet.standby
    values = { availability_zone = "ap-northeast-2c" }
  }

  assert {
    condition = (
      length(aws_instance.this) == 0 && length(terraform_data.ready) == 0 &&
      length(aws_ebs_volume.data) == 0 && length(aws_volume_attachment.data) == 0
    )
    error_message = "A standby must plan no EC2 instance, readiness gate or data volume."
  }

  assert {
    condition = (
      aws_autoscaling_group.this[0].min_size == 0 && aws_autoscaling_group.this[0].max_size == 1 &&
      aws_autoscaling_group.this[0].desired_capacity == 0 &&
      aws_autoscaling_group.this[0].availability_zones == toset(["ap-northeast-2c"]) && data.aws_subnet.standby[0].id == var.subnet_id &&
      length(aws_autoscaling_group.this[0].mixed_instances_policy) == 0 &&
      one(aws_autoscaling_group.this[0].instance_refresh).strategy == "Rolling" &&
      one(one(aws_autoscaling_group.this[0].instance_refresh).preferences).min_healthy_percentage == 0 &&
      aws_autoscaling_group.this[0].name == "aiops-host-redis-replica" && output.asg_name == "aiops-host-redis-replica"
    )
    error_message = "The standby group must start empty, hold at most one node in the zone of its subnet and allow zero nodes while one is replaced."
  }

  assert {
    condition = (
      one(aws_launch_template.this[0].instance_market_options).market_type == "spot" &&
      length(one(aws_launch_template.this[0].instance_market_options).spot_options) == 0 &&
      aws_launch_template.this[0].instance_type == "t3.micro" &&
      one(aws_launch_template.this[0].iam_instance_profile).name == "aiops-host-redis-replica" &&
      one(aws_launch_template.this[0].metadata_options).http_tokens == "required" &&
      one(aws_launch_template.this[0].block_device_mappings).device_name == "/dev/xvda" &&
      one(one(aws_launch_template.this[0].block_device_mappings).ebs).volume_size == 20 &&
      tobool(one(one(aws_launch_template.this[0].block_device_mappings).ebs).encrypted) &&
      length(aws_launch_template.this[0].network_interfaces) == 1 &&
      one(aws_launch_template.this[0].network_interfaces).device_index == 0 &&
      !tobool(one(aws_launch_template.this[0].network_interfaces).delete_on_termination)
    )
    error_message = "The standby must run as a Spot instance with an encrypted root volume, IMDSv2 and a primary interface that outlives it."
  }

  assert {
    condition = (
      one(aws_launch_template.this[0].tag_specifications).resource_type == "instance" &&
      one(aws_launch_template.this[0].tag_specifications).tags == tomap({
        Project = "test", Name = "aiops-host-redis-replica", MetricsRole = "redis", MetricsTargets = "node:9100 redis:9121"
      })
    )
    error_message = "The standby node must be tagged like any host, with the metrics role of its primary."
  }

  # 이름이 달라도 역할이 같은 수집기 하나만 본체 컨테이너를 따라 재시작한다.
  assert {
    condition = (
      length(split("PartOf=", base64decode(aws_launch_template.this[0].user_data))) == 2 &&
      strcontains(split("cat >/etc/systemd/system/aiops-redis-exporter.service", base64decode(aws_launch_template.this[0].user_data))[1], "PartOf=aiops-redis-replica.service\n") &&
      strcontains(base64decode(aws_launch_template.this[0].user_data), "WantedBy=aiops-redis-replica.service\n")
    )
    error_message = "Only the exporter named like the metrics role may follow the standby container."
  }

  # terraform test는 상태의 노드 수를 밖에서 바꿀 수 없어 소스로 단언한다.
  assert {
    condition = (
      length(aws_autoscaling_group.this) == 1 &&
      can(regex("\\n\\s*ignore_changes\\s*=\\s*\\[desired_capacity\\]", file("../modules/container_host/main.tf"))) &&
      can(regex("\\n\\s*ignore_changes\\s*=\\s*\\[image_id\\]", file("../modules/container_host/main.tf")))
    )
    error_message = "Terraform must not revert the node count adjusted outside Terraform or replace the node for a newer AMI."
  }
}

# plan에서 미정인 ID와 버전을 고정해 모의 apply로 배선을 확인한다. 대기 노드에는 준비 게이트가 없어 local-exec가 실행되지 않는다.
run "standby_wiring" {
  command = apply

  module {
    source = "../modules/container_host"
  }

  variables {
    name    = "redis-replica"
    standby = { metrics_role = "redis" }
  }

  override_resource {
    target = aws_network_interface.this
    values = { id = "eni-0123456789abcdef0", private_ip = "10.42.32.50" }
  }

  override_resource {
    target = aws_launch_template.this
    values = { id = "lt-0123456789abcdef0", latest_version = 7 }
  }

  assert {
    condition = (
      one(aws_launch_template.this[0].network_interfaces).network_interface_id == "eni-0123456789abcdef0" &&
      one(aws_autoscaling_group.this[0].launch_template).id == "lt-0123456789abcdef0" &&
      one(aws_autoscaling_group.this[0].launch_template).version == "7"
    )
    error_message = "The group must launch the latest numbered template version on the separate interface."
  }

  assert {
    condition = (
      output.stable_ip == "10.42.32.50" && output.private_ip == "10.42.32.50" &&
      output.wiring.stable_address && output.wiring.instance_type == "t3.micro" && output.wiring.subnet_id == var.subnet_id &&
      aws_network_interface.this[0].security_groups == toset([var.security_group_id])
    )
    error_message = "The standby must be reachable at the address of its interface in the supplied subnet and security group."
  }
}

run "reject_standby_with_data_volume" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    standby     = { metrics_role = "redis" }
    data_volume = { size_gib = 30, availability_zone = "ap-northeast-2a", container_path = "/data/db" }
  }

  expect_failures = [var.standby]
}

run "reject_standby_without_metrics_role" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    standby = { metrics_role = "" }
  }

  expect_failures = [var.standby]
}

run "reject_standby_root_volume_below_image" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    standby = { metrics_role = "redis", root_volume_size_gib = 7 }
  }

  expect_failures = [var.standby]
}

run "reject_standby_fractional_root_volume" {
  command = plan

  module {
    source = "../modules/container_host"
  }

  variables {
    standby = { metrics_role = "redis", root_volume_size_gib = 8.5 }
  }

  expect_failures = [var.standby]
}
