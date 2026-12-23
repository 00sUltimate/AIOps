mock_provider "aws" {
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }

  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }

  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }

  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/core-abcdef" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

override_data {
  target = module.observability.data.aws_ecr_repository.this["prometheus"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/prometheus"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/prometheus"
  }
}

override_data {
  target = module.observability.data.aws_ecr_repository.this["alertmanager"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/alertmanager"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/alertmanager"
  }
}

override_data {
  target = module.observability.data.aws_ecr_repository.this["grafana"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/grafana"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/grafana"
  }
}

override_data {
  target = data.aws_ecr_repository.this["prometheus"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/prometheus"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/prometheus"
  }
}

override_data {
  target = data.aws_ecr_repository.this["alertmanager"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/alertmanager"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/alertmanager"
  }
}

override_data {
  target = data.aws_ecr_repository.this["grafana"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/grafana"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/grafana"
  }
}

variables {
  # 모듈 직접 실행용
  name              = "aiops"
  region            = "ap-northeast-2"
  app_subnet_id     = "subnet-0123456789abcdef0"
  security_group_id = "sg-0123456789abcdef0"
  vpc_id            = "vpc-0123456789abcdef0"

  # env 루트 실행용
  aws_account_id                = "123456789012"
  network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
  app_image_tag                 = null
  was_release                   = null
  existing_ecr_repository_name  = null
}

run "module_is_opt_in" {
  command = plan

  module {
    source = "../modules/observability"
  }

  variables {
    # 웹훅 입력만으로는 아무것도 켜지지 않는다.
    alertmanager_webhook_url    = "http://10.42.0.10:8000/internal/v1/alerts"
    alertmanager_webhook_secret = { name = "aiops/core", key = "WEBHOOK_TOKEN" }
  }

  assert {
    condition = (
      length(aws_instance.monitoring) == 0 && length(aws_network_interface.monitoring) == 0 &&
      length(aws_iam_role.monitoring) == 0 && length(aws_iam_instance_profile.monitoring) == 0 &&
      length(aws_iam_role_policy_attachment.monitoring_ssm) == 0 && length(aws_iam_role_policy.monitoring) == 0 &&
      length(data.aws_ecr_repository.this) == 0 && length(data.aws_ecr_image.this) == 0 &&
      length(data.aws_secretsmanager_secret.webhook) == 0 &&
      output.instance_id == null && output.private_ip == null && output.monitoring_sg_id == null
    )
    error_message = "Without images the module must neither create nor look up anything."
  }
}

run "host_without_webhook" {
  module {
    source = "../modules/observability"
  }

  variables {
    images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
  }

  assert {
    condition = (
      aws_network_interface.monitoring[0].subnet_id == var.app_subnet_id &&
      aws_network_interface.monitoring[0].security_groups == toset([var.security_group_id]) &&
      one(aws_instance.monitoring[0].network_interface).network_interface_id == aws_network_interface.monitoring[0].id &&
      !one(aws_instance.monitoring[0].network_interface).delete_on_termination &&
      output.private_ip == aws_network_interface.monitoring[0].private_ip
    )
    error_message = "The host address must come from a separate interface in the app subnet that outlives the instance."
  }

  assert {
    condition = (
      aws_instance.monitoring[0].instance_type == "t3.small" &&
      one(aws_instance.monitoring[0].metadata_options).http_tokens == "required" &&
      one(aws_instance.monitoring[0].metadata_options).http_put_response_hop_limit == 1 &&
      one(aws_instance.monitoring[0].root_block_device).encrypted &&
      aws_iam_role.monitoring[0].name == "aiops-monitoring-ssm" &&
      aws_instance.monitoring[0].iam_instance_profile == aws_iam_instance_profile.monitoring[0].name &&
      aws_iam_role_policy_attachment.monitoring_ssm[0].policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    )
    error_message = "The host must keep its Session Manager role and keep the containers away from the instance role."
  }

  # 유닛의 이미지와 pull 하는 이미지를 통째로 비교해 태그나 다른 레지스트리가 섞이면 실패하게 한다.
  assert {
    condition = (
      toset(regexall("docker pull '([^']+)'", aws_instance.monitoring[0].user_data)[*][0]) == toset([
        "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/prometheus@${var.images.prometheus}",
        "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/grafana@${var.images.grafana}",
      ]) &&
      toset(regexall("(?m)^ExecStart=/usr/bin/docker run .* ([^ ]+)$", aws_instance.monitoring[0].user_data)[*][0]) ==
      toset(regexall("docker pull '([^']+)'", aws_instance.monitoring[0].user_data)[*][0])
    )
    error_message = "Only the Prometheus and Grafana ECR images may be pulled and run, by digest."
  }

  assert {
    condition = (
      regexall("--publish ([^ ]+)", aws_instance.monitoring[0].user_data)[*][0] == tolist(["127.0.0.1:3000:3000", "9090:9090"]) &&
      strcontains(aws_instance.monitoring[0].user_data, "--mount type=bind,src=/etc/monitoring/targets,dst=/etc/prometheus/targets,readonly") &&
      length(regexall("docker run [^\n]*--read-only --cap-drop ALL --security-opt no-new-privileges [^\n]*--memory [0-9]+m ", aws_instance.monitoring[0].user_data)) == 2
    )
    error_message = "Only Prometheus may listen beyond loopback, and every container must be hardened and limited in memory."
  }

  assert {
    condition = (
      !strcontains(aws_instance.monitoring[0].user_data, "alertmanager.service") &&
      !strcontains(aws_instance.monitoring[0].user_data, "secretsmanager") &&
      length(data.aws_secretsmanager_secret.webhook) == 0 &&
      toset(flatten([for statement in jsondecode(aws_iam_role_policy.monitoring[0].policy).Statement : statement.Action])) == toset([
        "ecr:GetAuthorizationToken", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability", "ec2:DescribeInstances",
      ]) &&
      toset(jsondecode(aws_iam_role_policy.monitoring[0].policy).Statement[1].Resource) == toset([
        "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/prometheus",
        "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/grafana",
      ])
    )
    error_message = "Without the webhook inputs there must be no Alertmanager unit and no permission to read a secret or its image, and without a WAS no permission on ECS."
  }

  # 셸이 해석하지 않는 heredoc 안에 스크립트 원문이 그대로 있어야 한다.
  assert {
    condition = (
      strcontains(aws_instance.monitoring[0].user_data, "\ncat >\"$base/discover_targets.py\" <<'PYTHON'\n${replace(file("../modules/observability/discover_targets.py"), "\r\n", "\n")}\nPYTHON\n") &&
      strcontains(aws_instance.monitoring[0].user_data, "\nExecStart=/usr/bin/python3 /opt/aiops-monitoring/discover_targets.py /etc/monitoring/targets vpc-0123456789abcdef0\n") &&
      strcontains(aws_instance.monitoring[0].user_data, "\nType=oneshot\nEnvironment=AWS_DEFAULT_REGION=ap-northeast-2\n") &&
      strcontains(aws_instance.monitoring[0].user_data, "/etc/systemd/system/aiops-discover-targets.timer <<'UNIT'\n") &&
      strcontains(aws_instance.monitoring[0].user_data, "\nOnCalendar=minutely\nAccuracySec=1s\n\n[Install]\nWantedBy=timers.target\n") &&
      length(regexall("(?m)^systemctl enable --now .* aiops-discover-targets\\.timer$", aws_instance.monitoring[0].user_data)) == 1
    )
    error_message = "The host must carry the discovery script and run it every minute, limited to its VPC."
  }

  # 쓰지 않는 Alertmanager 이미지도 게시됐는지는 plan에서 확인한다.
  assert {
    condition     = { for name, image in data.aws_ecr_image.this : name => image.image_digest } == { for name, digest in var.images : name => digest }
    error_message = "Plan must look up all three published images by digest."
  }
}

run "url_without_token_keeps_alertmanager_off" {
  command = plan

  module {
    source = "../modules/observability"
  }

  variables {
    images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    alertmanager_webhook_url = "http://10.42.0.10:8000/internal/v1/alerts"
  }

  assert {
    condition     = keys(local.container_options) == ["grafana", "prometheus"] && length(data.aws_secretsmanager_secret.webhook) == 0
    error_message = "A webhook URL alone must not start Alertmanager."
  }
}

run "token_without_url_keeps_alertmanager_off" {
  command = plan

  module {
    source = "../modules/observability"
  }

  variables {
    images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    alertmanager_webhook_secret = { name = "aiops/core", key = "WEBHOOK_TOKEN" }
  }

  assert {
    condition     = keys(local.container_options) == ["grafana", "prometheus"] && length(data.aws_secretsmanager_secret.webhook) == 0
    error_message = "A webhook token alone must not start Alertmanager or allow reading its secret."
  }
}

run "host_with_webhook" {
  module {
    source = "../modules/observability"
  }

  variables {
    images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    alertmanager_webhook_url    = "http://10.42.0.10:8000/internal/v1/alerts"
    alertmanager_webhook_secret = { name = "aiops/core", key = "WEBHOOK_TOKEN" }
    was_service                 = { cluster = "aiops-was", service = "aiops-was" }
  }

  assert {
    condition = (
      strcontains(aws_instance.monitoring[0].user_data, "\nExecStart=/usr/bin/python3 /opt/aiops-monitoring/discover_targets.py /etc/monitoring/targets vpc-0123456789abcdef0 aiops-was aiops-was\n") &&
      [
        for statement in jsondecode(aws_iam_role_policy.monitoring[0].policy).Statement : jsonencode(statement)
        if length(regexall("\"(ec2|ecs):", jsonencode(statement))) > 0
        ] == [
        jsonencode({ Effect = "Allow", Action = "ec2:DescribeInstances", Resource = "*" }),
        jsonencode({
          Effect    = "Allow"
          Action    = ["ecs:ListTasks", "ecs:DescribeTasks"]
          Resource  = "*"
          Condition = { ArnEquals = { "ecs:cluster" = "arn:aws:ecs:ap-northeast-2:123456789012:cluster/aiops-was" } }
        }),
      ]
    )
    error_message = "Discovery may only describe instances and read the tasks of the WAS cluster."
  }

  # EC2의 한도는 base64 이전 16384 바이트다. 주석이 한글이라 글자 수로는 재지 못한다.
  assert {
    condition     = length(base64encode(aws_instance.monitoring[0].user_data)) <= 21844
    error_message = "The largest user data must fit the 16 KiB limit."
  }

  assert {
    condition = (
      toset(regexall("docker pull '([^']+)'", aws_instance.monitoring[0].user_data)[*][0]) == toset([
        for name, digest in var.images : "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/${name}@${digest}"
      ]) &&
      toset(regexall("(?m)^ExecStart=/usr/bin/docker run .* ([^ ]+)$", aws_instance.monitoring[0].user_data)[*][0]) ==
      toset(regexall("docker pull '([^']+)'", aws_instance.monitoring[0].user_data)[*][0]) &&
      strcontains(aws_instance.monitoring[0].user_data, "systemctl enable --now aiops-alertmanager.service aiops-grafana.service aiops-prometheus.service")
    )
    error_message = "With the webhook inputs all three ECR images must be pulled, run and enabled by digest."
  }

  assert {
    condition     = regexall("--publish ([^ ]+)", aws_instance.monitoring[0].user_data)[*][0] == tolist(["127.0.0.1:9093:9093", "127.0.0.1:3000:3000", "9090:9090"])
    error_message = "Alertmanager and Grafana must listen on the host loopback only."
  }

  # t3.small의 메모리는 2048 MiB다. OS와 Docker 몫으로 512 MiB를 남긴다.
  assert {
    condition     = sum([for limit in regexall("--memory ([0-9]+)m ", aws_instance.monitoring[0].user_data)[*][0] : tonumber(limit)]) <= 1536
    error_message = "The container memory limits must fit the t3.small host."
  }

  assert {
    condition = (
      data.aws_secretsmanager_secret.webhook[0].name == "aiops/core" &&
      strcontains(aws_instance.monitoring[0].user_data, "--secret-id 'arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/core-abcdef'") &&
      strcontains(aws_instance.monitoring[0].user_data, "{\"environment\":{\"AIOPS_WEBHOOK_URL\":\"http://10.42.0.10:8000/internal/v1/alerts\"},\"secret_env\":{\"AIOPS_WEBHOOK_TOKEN\":\"WEBHOOK_TOKEN\"}}") &&
      strcontains(aws_instance.monitoring[0].user_data, "ExecStartPre=/usr/local/sbin/aiops-alertmanager-env\n") &&
      [for statement in jsondecode(aws_iam_role_policy.monitoring[0].policy).Statement : statement.Resource if contains(flatten([statement.Action]), "secretsmanager:GetSecretValue")] == ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/core-abcdef"]
    )
    error_message = "The host must pass the URL and one key of the named secret, and may read only that secret."
  }

  assert {
    condition = alltrue(flatten([
      for name, options in {
        alertmanager = [
          "--env-file /run/aiops-monitoring/alertmanager.env",
          "--tmpfs /run/alertmanager:uid=65534,gid=65534,mode=0700",
          "--mount type=bind,src=/srv/monitoring/alertmanager,dst=/alertmanager",
        ]
        grafana = [
          "--env GF_SECURITY_ADMIN_PASSWORD__FILE=/run/secrets/grafana-admin-password",
          "--mount type=bind,src=/opt/aiops-monitoring/grafana-admin-password,dst=/run/secrets/grafana-admin-password,readonly",
          "--mount type=bind,src=/srv/monitoring/grafana,dst=/var/lib/grafana",
        ]
        prometheus = [
          "--tmpfs /run/prometheus:uid=65534,gid=65534,mode=0700",
          "--mount type=bind,src=/srv/monitoring/prometheus,dst=/prometheus",
        ]
        } : [
        for option in concat(options, ["--network aiops-monitoring", "--log-opt max-size=10m --log-opt max-file=3"]) :
        strcontains(one(regexall("(?m)^ExecStart=/usr/bin/docker run --rm --name ${name} .*$", aws_instance.monitoring[0].user_data)), " ${option} ")
      ]
    ]))
    error_message = "Every container must join the shared network with bounded logs, keep its data on the host and get the paths and inputs its image needs."
  }

  assert {
    condition = (
      strcontains(aws_instance.monitoring[0].user_data, "\ndocker network inspect aiops-monitoring >/dev/null 2>&1 || docker network create aiops-monitoring\n") &&
      length(regexall("(?m)^Restart=always$", aws_instance.monitoring[0].user_data)) == 3
    )
    error_message = "The shared network must be created once and every unit must restart its container."
  }

  assert {
    condition = (
      strcontains(aws_instance.monitoring[0].user_data, "\n  openssl rand -hex 24 | tr -d '\\n' > \"$base/grafana-admin-password\"\n") &&
      length(regexall("> *\"\\$base/grafana-admin-password\"", aws_instance.monitoring[0].user_data)) == 1 &&
      !strcontains(aws_instance.monitoring[0].user_data, "GF_SECURITY_ADMIN_PASSWORD=")
    )
    error_message = "The Grafana password must be random, made on the host and passed only as a file."
  }
}

# host_with_webhook 이 만든 상태에 새 AMI 를 준다.
run "new_ami_keeps_the_host" {
  command = plan

  module {
    source = "../modules/observability"
  }

  variables {
    images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    alertmanager_webhook_url    = "http://10.42.0.10:8000/internal/v1/alerts"
    alertmanager_webhook_secret = { name = "aiops/core", key = "WEBHOOK_TOKEN" }
    was_service                 = { cluster = "aiops-was", service = "aiops-was" }
  }

  override_data {
    target = data.aws_ssm_parameter.al2023[0]
    values = { value = "ami-0fedcba9876543210" }
  }

  assert {
    condition     = data.aws_ssm_parameter.al2023[0].value == "ami-0fedcba9876543210" && aws_instance.monitoring[0].ami == "ami-0123456789abcdef0"
    error_message = "A new AMI must not replace the host and its local metrics."
  }
}

run "env_plans_nothing_by_default" {
  command = plan

  assert {
    condition = (
      output.observability == { instance_id = null, private_ip = null, alertmanager_enabled = false } &&
      !contains(keys(output.common.security_group_ids), "monitoring")
    )
    error_message = "Without observability_images neither the host nor its security group may be planned."
  }
}

# override_module 은 apply 로 상태가 생긴 뒤에 쓰면 Terraform 1.9.8 이 죽으므로 env_wiring 보다 먼저 돈다.
run "env_attaches_the_shared_security_group" {
  command = plan

  variables {
    observability_images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    app_image_tag = "temporary-was-v1"
  }

  override_module {
    target = module.common
    outputs = {
      security_group_ids = {
        alb        = "sg-00000000000000001"
        app        = "sg-00000000000000002"
        pgbouncer  = "sg-00000000000000003"
        postgres   = "sg-00000000000000004"
        monitoring = "sg-00000000000000005"
      }
      app_instance_profile_name = "aiops-app-ssm"
      app_instance_role_name    = "aiops-app-ssm"
    }
  }

  override_module {
    target = module.network
    outputs = {
      data_route_table_id = "rtb-0123456789abcdef0"
      vpc_id              = "vpc-0123456789abcdef0"
      vpc_cidr            = "10.42.0.0/16"
      public_subnet_ids   = { apne2-az1 = "subnet-00000000000000001", apne2-az2 = "subnet-00000000000000002" }
      app_subnet_ids      = { apne2-az1 = "subnet-00000000000000003", apne2-az2 = "subnet-00000000000000004" }
      data_subnet_ids     = { apne2-az1 = "subnet-00000000000000005", apne2-az2 = "subnet-00000000000000006" }
      primary             = { app_subnet_id = "subnet-00000000000000003", data_subnet_id = "subnet-00000000000000005" }
      scale_out           = { app_subnet_id = "subnet-00000000000000004" }
      app_placement       = { primary_subnet_id = "subnet-00000000000000003", scale_out_subnet_id = "subnet-00000000000000004" }
      storage_placement   = { data_subnet_id = "subnet-00000000000000005", data_subnet_availability_zone = "ap-northeast-2a" }
    }
  }

  assert {
    condition     = module.observability.monitoring_sg_id == "sg-00000000000000005" && !output.observability.alertmanager_enabled
    error_message = "The host must use the monitoring security group of the common module and run no Alertmanager without the webhook inputs."
  }

  assert {
    condition     = module.observability.discovery == { vpc_id = "vpc-0123456789abcdef0", was_service = { cluster = output.compute.cluster_name, service = output.compute.service_name } }
    error_message = "Discovery must be limited to the VPC of this deployment and look at the ECS cluster and service of the WAS."
  }
}

run "env_wiring" {
  variables {
    observability_images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    alertmanager_webhook_url    = "http://10.42.0.10:8000/internal/v1/alerts"
    alertmanager_webhook_secret = { name = "aiops/core", key = "WEBHOOK_TOKEN" }
    # 모니터링이 ECS 서비스에 다시 의존하면 prevent_destroy인 WAS 저장소까지 적용돼 이 파일이 정리 단계에서 실패한다.
    existing_ecr_repository_name = null
  }

  # 다른 모듈의 local-exec과 무관하게 관측 모듈과 그 의존만 적용한다.
  plan_options {
    target = [module.observability]
  }

  assert {
    condition = (
      output.observability.instance_id != null && output.observability.private_ip != null &&
      contains(keys(module.common.security_group_ids), "monitoring") && output.observability.alertmanager_enabled
    )
    error_message = "The images and both webhook inputs must reach the host, and the images must create the shared security group."
  }
}

run "reject_observability_image_tag" {
  command = plan

  variables {
    observability_images = {
      prometheus   = "v3.17.0"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
  }

  expect_failures = [var.observability_images]
}

run "reject_webhook_url_with_whitespace" {
  command = plan

  variables {
    alertmanager_webhook_url = "http://10.42.0.10:8000/alerts\nX=1"
  }

  expect_failures = [var.alertmanager_webhook_url]
}

run "reject_incomplete_webhook_secret" {
  command = plan

  variables {
    alertmanager_webhook_secret = { name = "aiops/core", key = "" }
  }

  expect_failures = [var.alertmanager_webhook_secret]
}

run "cadvisor_tags_the_host" {
  command = plan

  module {
    source = "../modules/observability"
  }

  variables {
    images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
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
      aws_instance.monitoring[0].tags == tomap({ Name = "aiops-monitoring", MetricsRole = "monitoring", MetricsTargets = "cadvisor:9101" }) &&
      strcontains(aws_instance.monitoring[0].user_data, "\nsystemctl enable --now aiops-cadvisor-exporter.service\n")
    )
    error_message = "The monitoring host must run cAdvisor and be tagged as its target."
  }
}
