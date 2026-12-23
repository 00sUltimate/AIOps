mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

variables {
  aws_account_id                = "123456789012"
  network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
  app_image_tag                 = "temporary-was-v1"
  was_release                   = null
  existing_ecr_repository_name  = null
  mongodb_image_digest          = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
  observability_images = {
    prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
    alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
    grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
  }
  core_image_digest = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
}

run "core_disabled_without_digest" {
  command = plan

  variables {
    core_image_digest = null
  }

  assert {
    condition = (
      length(module.core) == 0 && length(aws_iam_role_policy.core_actions) == 0 && length(aws_iam_role_policy.core_scaling) == 0 && output.core == null &&
      !contains(keys(output.common.security_group_ids), "core") &&
      length([for name in module.common.internal_connections : name if strcontains(name, "core")]) == 0 &&
      !output.observability.alertmanager_enabled
    )
    error_message = "Without a core digest no core host, permission, security group or webhook may be planned."
  }
}

run "webhook_inputs_without_core" {
  command = plan

  variables {
    core_image_digest           = null
    alertmanager_webhook_url    = "http://10.42.0.10:8000/internal/v1/alerts"
    alertmanager_webhook_secret = { name = "aiops/example", key = "WEBHOOK_TOKEN" }
  }

  assert {
    condition = (
      output.observability.alertmanager_enabled &&
      local.alertmanager_webhook.url == "http://10.42.0.10:8000/internal/v1/alerts" &&
      local.alertmanager_webhook.secret == { name = "aiops/example", key = "WEBHOOK_TOKEN" }
    )
    error_message = "Without a core the webhook inputs must still configure Alertmanager."
  }
}

# 첫 plan에서는 코어 · 모니터링 · MongoDB의 주소가 모두 미정이다. 그래도 Alertmanager를 켤지는 정해져야 한다.
run "first_plan" {
  command = plan

  assert {
    condition = (
      length(module.core) == 1 && output.core.port == 8080 && output.observability.alertmanager_enabled &&
      toset([for name in module.common.internal_connections : name if strcontains(name, "core")]) == toset(["monitoring_to_core", "monitoring_to_core_cadvisor", "core_to_monitoring", "core_to_mongodb"])
    )
    error_message = "A core digest must plan the host, its connections and Alertmanager before any address is known."
  }

  # 문장을 통째로 비교해 액션이나 리소스가 넓어지면 실패하게 한다.
  assert {
    condition = (
      aws_iam_role_policy.core_actions[0].role == "aiops-host-core" &&
      [for statement in jsondecode(aws_iam_role_policy.core_actions[0].policy).Statement : jsonencode(statement)] == [
        jsonencode({ Effect = "Allow", Action = "elasticloadbalancing:DescribeTargetHealth", Resource = "*" }),
        jsonencode({
          Effect   = "Allow"
          Action   = ["ecs:DescribeServices", "ecs:UpdateService"]
          Resource = "arn:aws:ecs:ap-northeast-2:123456789012:service/aiops-was/aiops-was"
        }),
        jsonencode({ Effect = "Allow", Action = "ecs:StopTask", Resource = "arn:aws:ecs:ap-northeast-2:123456789012:task/aiops-was/*" }),
        jsonencode({
          Effect    = "Allow"
          Action    = "ecs:ListTasks"
          Resource  = "*"
          Condition = { ArnEquals = { "ecs:cluster" = "arn:aws:ecs:ap-northeast-2:123456789012:cluster/aiops-was" } }
        }),
      ]
    )
    error_message = "The core may only adjust the named WAS service and stop tasks of its cluster."
  }
}

run "core_host_wiring" {
  command = plan

  variables {
    core_secret_name     = "aiops/core-test"
    core_boot_generation = 2
  }

  override_module {
    target = module.common
    outputs = {
      security_group_ids = {
        alb        = "sg-00000000000000001"
        app        = "sg-00000000000000002"
        pgbouncer  = "sg-00000000000000003"
        postgres   = "sg-00000000000000004"
        mongodb    = "sg-00000000000000005"
        monitoring = "sg-00000000000000006"
        core       = "sg-00000000000000007"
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

  override_module {
    target  = module.mongodb
    outputs = { private_ip = "10.42.32.50", data_volume_id = "vol-0123456789abcdef0" }
  }

  override_module {
    target  = module.observability
    outputs = { private_ip = "10.42.16.20", instance_id = "i-0123456789abcdef0", alertmanager_enabled = true }
  }

  override_module {
    target = module.compute
    outputs = {
      was_service             = { cluster = "aiops-was", service = "aiops-was" }
      was_max_count           = 6
      was_scalable_target_arn = "arn:aws:application-autoscaling:ap-northeast-2:123456789012:scalable-target/0ec51234567890abcdef1234567890abcdef"
      target_group_arn        = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:targetgroup/was-example/0123456789abcdef"
    }
  }

  assert {
    condition = (
      module.core[0].wiring.image_repository == "tripadvisor/infcore" &&
      module.core[0].wiring.image_digest == var.core_image_digest &&
      module.core[0].wiring.instance_type == "t3.small" &&
      module.core[0].wiring.subnet_id == "subnet-00000000000000003" &&
      module.core[0].wiring.security_group_ids == toset(["sg-00000000000000007"]) &&
      module.core[0].wiring.stable_address &&
      module.core[0].wiring.boot_generation == 2 &&
      module.core[0].wiring.ready_command == "curl -fsS -o /dev/null --max-time 10 http://127.0.0.1:8080/actuator/health"
    )
    error_message = "The core must run its own image on a t3.small in the primary app subnet with its own security group and a stable address, and be ready only once it is healthy."
  }

  # 통째로 비교하므로 비밀값의 변수나 ASG · LLM 설정이 섞이면 실패한다.
  assert {
    condition = (
      module.core[0].wiring.environment == tomap({
        AIOPS_MODE             = "DRY_RUN"
        AWS_REGION             = "ap-northeast-2"
        AIOPS_PROMETHEUS_URL   = "http://10.42.16.20:9090"
        AIOPS_MONGODB_URI      = "mongodb://$${MONGO_CORE_USER}:$${MONGO_CORE_PASSWORD}@10.42.32.50:27017/aiops"
        AIOPS_ECS_CLUSTER      = "aiops-was"
        AIOPS_ECS_SERVICE      = "aiops-was"
        AIOPS_ECS_MAX_COUNT    = "6"
        AIOPS_TARGET_GROUP_ARN = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:targetgroup/was-example/0123456789abcdef"
      }) &&
      module.core[0].wiring.secret_name == "aiops/core-test" &&
      module.core[0].wiring.secret_env == tomap({
        AIOPS_CONSOLE_PASSWORD = "AIOPS_CONSOLE_PASSWORD"
        AIOPS_WEBHOOK_TOKEN    = "AIOPS_WEBHOOK_TOKEN"
        MONGO_CORE_USER        = "MONGO_CORE_USER"
        MONGO_CORE_PASSWORD    = "MONGO_CORE_PASSWORD"
      })
    )
    error_message = "By default the core must only record decisions, reach Prometheus and MongoDB by address, know the WAS service and need no LLM key."
  }

  # 문장을 통째로 비교해 액션이나 리소스가 넓어지면 실패하게 한다.
  assert {
    condition = (
      aws_iam_role_policy.core_scaling[0].role == "aiops-host-core" &&
      [for statement in jsondecode(aws_iam_role_policy.core_scaling[0].policy).Statement : jsonencode(statement)] == [
        jsonencode({ Effect = "Allow", Action = "application-autoscaling:DescribeScalableTargets", Resource = "*" }),
        jsonencode({
          Effect   = "Allow"
          Action   = "application-autoscaling:RegisterScalableTarget"
          Resource = "arn:aws:application-autoscaling:ap-northeast-2:123456789012:scalable-target/0ec51234567890abcdef1234567890abcdef"
        }),
      ]
    )
    error_message = "The core may read scalable targets but register only the target of the WAS service."
  }
}

# 위 run 은 compute 의 출력을 바꿔치기하므로, 실제 모듈이 주는 이름과 상한을 따로 본다.
run "core_task_limit_from_compute" {
  command = plan

  override_module {
    target  = module.mongodb
    outputs = { private_ip = "10.42.32.50", data_volume_id = "vol-0123456789abcdef0" }
  }

  override_module {
    target  = module.observability
    outputs = { private_ip = "10.42.16.20", instance_id = "i-0123456789abcdef0", alertmanager_enabled = true }
  }

  assert {
    condition = (
      module.core[0].wiring.environment["AIOPS_ECS_MAX_COUNT"] == "6" &&
      module.core[0].wiring.environment["AIOPS_ECS_CLUSTER"] == "aiops-was" &&
      module.core[0].wiring.environment["AIOPS_ECS_SERVICE"] == "aiops-was" &&
      length(aws_iam_role_policy.core_scaling) == 1
    )
    error_message = "The core must get the six-task limit, the plain cluster and service names and the scaling permission."
  }
}

run "core_with_llm" {
  command = plan

  variables {
    core_mode = "AUTO"
    core_llm  = { base_url = "https://gateway.example/v1", model = "example-model" }
  }

  override_module {
    target  = module.mongodb
    outputs = { private_ip = "10.42.32.50", data_volume_id = "vol-0123456789abcdef0" }
  }

  override_module {
    target  = module.observability
    outputs = { private_ip = "10.42.16.20", instance_id = "i-0123456789abcdef0", alertmanager_enabled = true }
  }

  assert {
    condition = (
      module.core[0].wiring.environment["AIOPS_MODE"] == "AUTO" &&
      module.core[0].wiring.environment["AIOPS_LLM_BASE_URL"] == "https://gateway.example/v1" &&
      module.core[0].wiring.environment["AIOPS_LLM_MODEL"] == "example-model" &&
      !contains(keys(module.core[0].wiring.environment), "AIOPS_LLM_API_KEY") &&
      module.core[0].wiring.secret_env["AIOPS_LLM_API_KEY"] == "AIOPS_LLM_API_KEY"
    )
    error_message = "The gateway and model must be plain values and the key must come from the core secret."
  }
}

run "core_without_was" {
  command = plan

  variables {
    app_image_tag = null
  }

  override_module {
    target  = module.mongodb
    outputs = { private_ip = "10.42.32.50", data_volume_id = "vol-0123456789abcdef0" }
  }

  override_module {
    target  = module.observability
    outputs = { private_ip = "10.42.16.20", instance_id = "i-0123456789abcdef0", alertmanager_enabled = true }
  }

  assert {
    condition = (
      length(setintersection(keys(module.core[0].wiring.environment), ["AIOPS_ECS_CLUSTER", "AIOPS_ECS_SERVICE", "AIOPS_ECS_MAX_COUNT", "AIOPS_TARGET_GROUP_ARN"])) == 0 &&
      length(aws_iam_role_policy.core_scaling) == 0 &&
      flatten([for statement in jsondecode(aws_iam_role_policy.core_actions[0].policy).Statement : statement.Action]) == ["elasticloadbalancing:DescribeTargetHealth"]
    )
    error_message = "Without a WAS the core must get no ECS target and no ECS permission."
  }
}

run "alertmanager_posts_to_the_core" {
  command = plan

  override_module {
    target  = module.core
    outputs = { stable_ip = "10.42.16.30", private_ip = "10.42.16.99", role_name = "aiops-host-core" }
  }

  assert {
    condition = (
      local.alertmanager_webhook.url == "http://10.42.16.30:8080/internal/v1/alerts" &&
      local.alertmanager_webhook.secret == { name = "aiops/core", key = "AIOPS_WEBHOOK_TOKEN" } &&
      output.observability.alertmanager_enabled
    )
    error_message = "Alertmanager must post to the fixed address of the core with the token from the core secret."
  }
}

run "reject_core_image_tag" {
  command = plan

  variables {
    core_image_digest = "latest"
  }

  expect_failures = [var.core_image_digest]
}

run "reject_core_without_mongodb" {
  command = plan

  variables {
    mongodb_image_digest = null
  }

  expect_failures = [var.core_image_digest]
}

run "reject_core_without_monitoring" {
  command = plan

  variables {
    observability_images = null
  }

  expect_failures = [var.core_image_digest]
}

run "reject_core_with_webhook_url" {
  command = plan

  variables {
    alertmanager_webhook_url = "http://10.42.0.10:8000/internal/v1/alerts"
  }

  expect_failures = [var.core_image_digest]
}

run "reject_core_with_webhook_secret" {
  command = plan

  variables {
    alertmanager_webhook_secret = { name = "aiops/example", key = "WEBHOOK_TOKEN" }
  }

  expect_failures = [var.core_image_digest]
}

run "reject_unknown_mode" {
  command = plan

  variables {
    core_mode = "auto"
  }

  expect_failures = [var.core_mode]
}

run "reject_empty_llm_model" {
  command = plan

  variables {
    core_llm = { base_url = "https://gateway.example/v1", model = "" }
  }

  expect_failures = [var.core_llm]
}

run "reject_llm_url_port" {
  command = plan

  variables {
    core_llm = { base_url = "http://gateway.example:8000/v1", model = "example-model" }
  }

  expect_failures = [var.core_llm]
}

run "reject_llm_url_credentials" {
  command = plan

  variables {
    core_llm = { base_url = "https://user:example@gateway.example/v1", model = "example-model" }
  }

  expect_failures = [var.core_llm]
}

run "reject_llm_url_without_scheme" {
  command = plan

  variables {
    core_llm = { base_url = "gateway.example/v1", model = "example-model" }
  }

  expect_failures = [var.core_llm]
}

run "reject_fractional_core_boot_generation" {
  command = plan

  variables {
    core_boot_generation = 1.5
  }

  expect_failures = [var.core_boot_generation]
}

run "reject_negative_core_boot_generation" {
  command = plan

  variables {
    core_boot_generation = -1
  }

  expect_failures = [var.core_boot_generation]
}

# 모니터링 호스트가 코어의 준비 게이트에 의존하면 그 local-exec가 실행돼 최대 15분 기다린 뒤 실패한다.
run "monitoring_does_not_wait_for_the_core" {
  command = apply

  plan_options {
    target = [module.observability]
  }

  assert {
    condition     = output.observability.alertmanager_enabled && output.observability.instance_id != null
    error_message = "The monitoring host must be created without waiting for the core to boot."
  }
}
