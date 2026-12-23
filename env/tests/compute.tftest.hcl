mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { name = "ap-northeast-2" }
  }

  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:aiops/was-abc123" }
  }

  mock_data "aws_acm_certificate" {
    defaults = { arn = "arn:aws:acm:ap-northeast-2:123456789012:certificate/01234567-89ab-cdef-0123-456789abcdef" }
  }

  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z1234567890" }
  }

  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/aiops-was-execution" }
  }

  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:listener/app/aiops-was/0123456789abcdef/0123456789abcdef" }
  }

  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }

  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }

  mock_data "aws_ecr_repository" {
    defaults = {
      repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/was-api"
      arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/was-api"
    }
  }

  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
  }

  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }

  mock_resource "aws_autoscaling_group" {
    defaults = { arn = "arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:01234567-89ab-cdef-0123-456789abcdef:autoScalingGroupName/aiops-ecs" }
  }

  mock_resource "aws_lb" {
    defaults = {
      arn      = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/aiops-was/0123456789abcdef"
      dns_name = "was-test.ap-northeast-2.elb.amazonaws.com"
      zone_id  = "ZALB123"
    }
  }

  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:targetgroup/aiops-was/0123456789abcdef" }
  }

  mock_resource "aws_ecs_cluster" {
    defaults = { arn = "arn:aws:ecs:ap-northeast-2:123456789012:cluster/aiops-was" }
  }

  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:ap-northeast-2:123456789012:task-definition/aiops-was:1" }
  }
}

variables {
  name                      = "aiops"
  vpc_id                    = "vpc-0123456789abcdef0"
  public_subnet_ids         = ["subnet-00000000000000001", "subnet-00000000000000002"]
  primary_app_subnet_id     = "subnet-00000000000000011"
  scale_out_app_subnet_id   = "subnet-00000000000000012"
  alb_security_group_id     = "sg-00000000000000001"
  app_security_group_id     = "sg-00000000000000002"
  app_instance_profile_name = "aiops-app-ssm"
  app_instance_role_name    = "aiops-app-ssm"
  app_port                  = 8081

  # 로컬 terraform.tfvars의 실제 WAS 설정과 테스트 입력을 분리한다.
  existing_ecr_repository_name = null
  app_image_tag                = null
  app_health_path              = "/health"
}

run "registry_before_first_image" {
  command = plan

  module {
    source = "../modules/compute"
  }

  assert {
    condition = (
      aws_ecr_repository.app[0].image_tag_mutability == "IMMUTABLE" &&
      aws_ecr_repository.app[0].name == "aiops-was" && output.alb_dns_name == null && output.target_group_arn == null &&
      length(aws_ecs_service.app) == 0 && length(aws_autoscaling_group.ecs) == 0 && length(aws_lb.app) == 0 &&
      length(aws_appautoscaling_target.was) == 0 && length(aws_appautoscaling_policy.was_cpu) == 0 && output.was_scalable_target_arn == null
    )
    error_message = "Before the first image, the compute module must provision the registry without starting the runtime."
  }
}

run "deploy_was_from_ecr" {
  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "temporary-was-v1"
  }

  # mock 기본값은 두 그룹의 ID · ARN 이 같아, 뒤바뀐 연결을 잡으려면 한쪽을 다르게 준다.
  override_resource {
    target = aws_launch_template.ecs_host["scale-out"]
    values = { id = "lt-0123456789abcdef1", latest_version = 1 }
  }

  override_resource {
    target = aws_autoscaling_group.ecs["scale-out"]
    values = { arn = "arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:01234567-89ab-cdef-0123-456789abcde0:autoScalingGroupName/aiops-ecs-scale-out" }
  }

  assert {
    condition = (
      aws_autoscaling_group.ecs["primary"].vpc_zone_identifier == toset([var.primary_app_subnet_id]) &&
      aws_autoscaling_group.ecs["scale-out"].vpc_zone_identifier == toset([var.scale_out_app_subnet_id]) &&
      alltrue([for host in aws_launch_template.ecs_host :
        !one(host.network_interfaces).associate_public_ip_address &&
        one(host.iam_instance_profile).name == var.app_instance_profile_name
      ]) &&
      aws_iam_role_policy_attachment.ecs_host[0].role == var.app_instance_role_name
    )
    error_message = "ECS workers must stay private, reuse the app instance profile, and use one app subnet per group."
  }

  assert {
    condition = (
      { for key, group in aws_autoscaling_group.ecs : key => "${group.min_size}-${group.max_size}" } ==
      { primary = "1-1", scale-out = "0-3" } &&
      { for key, group in aws_autoscaling_group.ecs : key => group.protect_from_scale_in } ==
      { primary = false, scale-out = true } &&
      { for key, host in aws_launch_template.ecs_host : key => join(",", host.instance_market_options[*].market_type) } ==
      { primary = "", scale-out = "spot" }
    )
    error_message = "Only the scale-out group may use Spot, starting at zero and growing to three protected hosts; primary stays one On-Demand host."
  }

  assert {
    condition = aws_launch_template.ecs_host["primary"].id != aws_launch_template.ecs_host["scale-out"].id && alltrue([for key, group in aws_autoscaling_group.ecs :
      one(group.launch_template).id == aws_launch_template.ecs_host[key].id &&
      group.wait_for_capacity_timeout == "0" &&
      one(group.tag).key == "AmazonECSManaged" && one(group.tag).value == "true" && one(group.tag).propagate_at_launch
    ])
    error_message = "Each group must use its own launch template, keep the tag ECS needs, and join its capacity provider without waiting for hosts."
  }

  # 적지 않은 desired_capacity 는 계산값이라 mock 이 채우므로 소스로 단언한다.
  assert {
    condition     = length(aws_autoscaling_group.ecs) == 2 && !can(regex("\\n\\s*desired_capacity\\s*=", file("../modules/compute/workers.tf")))
    error_message = "Terraform must not set the host count that ECS managed scaling adjusts."
  }

  assert {
    condition = (
      aws_autoscaling_group.ecs["primary"].arn != aws_autoscaling_group.ecs["scale-out"].arn &&
      { for key, provider in aws_ecs_capacity_provider.ecs : key => one(one(provider.auto_scaling_group_provider).managed_scaling).status } ==
      { primary = "DISABLED", scale-out = "ENABLED" } &&
      { for key, provider in aws_ecs_capacity_provider.ecs : key => one(provider.auto_scaling_group_provider).managed_termination_protection } ==
      { primary = "DISABLED", scale-out = "ENABLED" } &&
      alltrue([for key, provider in aws_ecs_capacity_provider.ecs :
        one(provider.auto_scaling_group_provider).managed_draining == "ENABLED" &&
        one(one(provider.auto_scaling_group_provider).managed_scaling).instance_warmup_period == 300 &&
        one(provider.auto_scaling_group_provider).auto_scaling_group_arn == aws_autoscaling_group.ecs[key].arn
      ]) &&
      aws_ecs_cluster_capacity_providers.app[0].cluster_name == aws_ecs_cluster.app[0].name &&
      aws_ecs_cluster_capacity_providers.app[0].capacity_providers == toset(["aiops-was-primary", "aiops-was-scale-out"])
    )
    error_message = "Each provider must use its own group; ECS must scale and protect only the scale-out group with a 300-second warmup, drain both, and have both providers attached to the cluster."
  }

  assert {
    condition = (
      aws_ecs_service.app[0].desired_count == 1 &&
      aws_ecs_service.app[0].launch_type != "EC2" &&
      aws_ecs_service.app[0].availability_zone_rebalancing == "DISABLED" &&
      { for item in aws_ecs_service.app[0].capacity_provider_strategy : item.capacity_provider => "base ${coalesce(item.base, 0)} weight ${item.weight}" } ==
      { aiops-was-primary = "base 1 weight 1", aiops-was-scale-out = "base 0 weight 1000" } &&
      one(aws_ecs_service.app[0].ordered_placement_strategy).type == "spread" &&
      one(aws_ecs_service.app[0].ordered_placement_strategy).field == "attribute:ecs.availability-zone"
    )
    error_message = "The service must start one task on the primary host and send the rest to the scale-out group."
  }

  # terraform test 는 상태의 desired_count 만 밖에서 바꿀 수 없어 (설정값이라 override 불가) 소스로 단언한다.
  assert {
    condition     = length(aws_ecs_service.app) == 1 && can(regex("\\n\\s*ignore_changes\\s*=\\s*\\[desired_count\\]", file("../modules/compute/ecs.tf")))
    error_message = "Terraform must not revert the task count adjusted outside Terraform."
  }

  assert {
    condition = (
      aws_appautoscaling_target.was[0].service_namespace == "ecs" &&
      aws_appautoscaling_target.was[0].resource_id == "service/${output.was_service.cluster}/${output.was_service.service}" &&
      aws_appautoscaling_target.was[0].scalable_dimension == "ecs:service:DesiredCount" &&
      aws_appautoscaling_target.was[0].min_capacity == 1 && aws_appautoscaling_target.was[0].max_capacity == 4 &&
      aws_appautoscaling_policy.was_cpu[0].policy_type == "TargetTrackingScaling" &&
      aws_appautoscaling_policy.was_cpu[0].service_namespace == "ecs" &&
      aws_appautoscaling_policy.was_cpu[0].resource_id == aws_appautoscaling_target.was[0].resource_id &&
      aws_appautoscaling_policy.was_cpu[0].scalable_dimension == "ecs:service:DesiredCount" &&
      one(aws_appautoscaling_policy.was_cpu[0].target_tracking_scaling_policy_configuration).target_value == 60 &&
      one(one(aws_appautoscaling_policy.was_cpu[0].target_tracking_scaling_policy_configuration).predefined_metric_specification).predefined_metric_type == "ECSServiceAverageCPUUtilization" &&
      one(aws_appautoscaling_policy.was_cpu[0].target_tracking_scaling_policy_configuration).scale_in_cooldown == 300 &&
      one(aws_appautoscaling_policy.was_cpu[0].target_tracking_scaling_policy_configuration).scale_out_cooldown == 300 &&
      one(aws_appautoscaling_policy.was_cpu[0].target_tracking_scaling_policy_configuration).disable_scale_in != true &&
      length(aws_appautoscaling_target.was[0].suspended_state) == 0 &&
      output.was_scalable_target_arn == aws_appautoscaling_target.was[0].arn && output.was_max_count == 6
    )
    error_message = "The WAS service must scale between one and four tasks on a 60 percent average CPU target in both directions with 300-second cooldowns, with six tasks as the hard limit."
  }

  # 위의 desired_count 와 같은 이유로 소스로 단언한다.
  assert {
    condition     = length(aws_appautoscaling_target.was) == 1 && can(regex("\\n\\s*ignore_changes\\s*=\\s*\\[max_capacity\\]", file("../modules/compute/ecs.tf")))
    error_message = "Terraform must not revert the maximum task count raised by the core."
  }

  assert {
    condition = (
      length(aws_appautoscaling_policy.was_cpu) == 1 &&
      can(regex("\\n\\s*replace_triggered_by\\s*=\\s*\\[aws_ecs_service\\.app\\[0\\]\\.id\\]", file("../modules/compute/ecs.tf"))) &&
      can(regex("\\n\\s*replace_triggered_by\\s*=\\s*\\[aws_appautoscaling_target\\.was\\[0\\]\\.arn\\]", file("../modules/compute/ecs.tf")))
    )
    error_message = "Replacing the service must recreate the scaling target, and replacing the target must recreate its policy."
  }

  assert {
    condition = (
      aws_lb.app[0].subnets == var.public_subnet_ids &&
      contains(aws_lb.app[0].security_groups, var.alb_security_group_id) &&
      aws_lb_listener.http[0].port == 80 &&
      one(aws_lb_listener.http[0].default_action).type == "forward" &&
      length(aws_iam_role.was_execution) == 0 && length(data.aws_secretsmanager_secret.was) == 0 &&
      aws_lb_target_group.app[0].target_type == "ip" && aws_lb_target_group.app[0].port == var.app_port &&
      one(aws_lb_target_group.app[0].health_check).path == "/health" &&
      one(aws_ecs_service.app[0].load_balancer).target_group_arn == aws_lb_target_group.app[0].arn &&
      output.target_group_arn == aws_lb_target_group.app[0].arn &&
      one(aws_ecs_service.app[0].load_balancer).container_port == var.app_port &&
      contains(one(aws_ecs_service.app[0].network_configuration).security_groups, var.app_security_group_id) &&
      toset(one(aws_ecs_service.app[0].network_configuration).subnets) == toset([var.primary_app_subnet_id, var.scale_out_app_subnet_id]) &&
      !one(aws_ecs_service.app[0].network_configuration).assign_public_ip &&
      aws_ecs_task_definition.app[0].network_mode == "awsvpc" &&
      one(one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).portMappings).containerPort == var.app_port &&
      startswith(one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).image, "${output.repository_url}@sha256:")
    )
    error_message = "The public ALB must forward to the private ECS task IP and health-check the container's configured application port."
  }
}

run "existing_repository_without_runtime" {
  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
  }

  assert {
    condition = (
      length(aws_ecr_repository.app) == 0 &&
      length(data.aws_ecr_image.app) == 0 &&
      length(aws_ecs_service.app) == 0 &&
      endswith(output.repository_url, "/tripadvisor/was-api")
    )
    error_message = "Reading an existing repository must not create a registry or start ECS without an image."
  }
}

run "deploy_existing_was" {
  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "bd365270a55412ca3e98cc649c9e533381b5ed20"
    expected_image_digest        = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    app_health_path              = "/healthz"
    app_port                     = 8080
  }

  assert {
    condition = (
      length(aws_ecr_repository.app) == 0 &&
      one(aws_ecs_service.app[0].deployment_circuit_breaker).enable &&
      one(aws_ecs_service.app[0].deployment_circuit_breaker).rollback &&
      aws_ecs_task_definition.app[0].skip_destroy &&
      output.task_definition_arn == aws_ecs_task_definition.app[0].arn &&
      output.service_name == aws_ecs_service.app[0].name &&
      data.aws_ecr_image.app[0].repository_name == "tripadvisor/was-api" &&
      data.aws_ecr_image.app[0].image_tag == var.app_image_tag &&
      one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).image == "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/was-api@${data.aws_ecr_image.app[0].image_digest}" &&
      one(aws_lb_target_group.app[0].health_check).path == "/healthz"
    )
    error_message = "ECS must pin the selected external image by digest and check the actual application path."
  }

  assert {
    condition = (
      length(data.aws_acm_certificate.was) == 0 && length(data.aws_route53_zone.was) == 0 &&
      length(aws_lb_listener.https) == 0 && length(aws_route53_record.was) == 0 && output.https_host == null &&
      one(one(aws_lb_listener.http[0].default_action).fixed_response).status_code == "404" &&
      one(aws_lb_listener_rule.health[0].action).target_group_arn == aws_lb_target_group.app[0].arn &&
      length(aws_lb_listener_rule.health[0].condition) == 2 &&
      anytrue([for c in aws_lb_listener_rule.health[0].condition : try(one(one(c.path_pattern).values) == "/healthz", false)]) &&
      anytrue([for c in aws_lb_listener_rule.health[0].condition : try(one(one(c.http_request_method).values) == "GET", false)])
    )
    error_message = "Bootstrap must expose only GET /healthz without requiring a certificate or domain."
  }

  assert {
    condition = (
      aws_ecs_task_definition.app[0].execution_role_arn == aws_iam_role.was_execution[0].arn &&
      aws_ecs_task_definition.app[0].memory == "768" &&
      aws_ecs_service.app[0].health_check_grace_period_seconds == 180 &&
      one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).logConfiguration ==
      { logDriver = "json-file", options = { max-size = "10m", max-file = "3" } } &&
      alltrue([for a in flatten([for s in jsondecode(aws_iam_role_policy.was_execution[0].policy).Statement : s.Action]) : !startswith(a, "logs:")]) &&
      one(one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).environment).name == "SERVER_PORT" &&
      toset([for s in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).secrets : s.name]) ==
      toset(["DB_URL", "DB_USERNAME", "DB_PASSWORD", "JWT_SECRET", "DATA_GO_KR_SERVICE_KEY"]) &&
      alltrue([for s in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).secrets :
        s.valueFrom == "${data.aws_secretsmanager_secret.was[0].arn}:${s.name}::"
      ]) &&
      jsondecode(aws_iam_role_policy.was_execution[0].policy).Statement[0].Resource == data.aws_secretsmanager_secret.was[0].arn
    )
    error_message = "Only the ECS execution role should fetch the five required Spring settings at startup."
  }

  # t3.small의 ECS 등록 메모리 추정값 1894MiB에서 cAdvisor 예약 128MiB를 뺀 안에 태스크 2개가 들어가야 한다.
  assert {
    condition     = 2 * tonumber(aws_ecs_task_definition.app[0].memory) <= 1894 - 128
    error_message = "Two WAS tasks must fit one ECS host after the cAdvisor reservation."
  }
}

# 전달기가 없을 때 컨테이너가 하나이고 json-file을 쓰는 것은 위 deploy_existing_was가 확인한다.
run "log_forwarder_sidecar" {
  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "bd365270a55412ca3e98cc649c9e533381b5ed20"
    expected_image_digest        = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    app_health_path              = "/healthz"
    app_port                     = 8080
    was_log_forwarder = {
      image_digest = "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
      mongo_host   = "10.42.3.40"
      mongo_db     = "aiops"
    }
  }

  override_data {
    target = data.aws_ecr_repository.log_forwarder[0]
    values = {
      repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/fluentd"
      arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/fluentd"
    }
  }

  assert {
    condition = (
      [for c in jsondecode(aws_ecs_task_definition.app[0].container_definitions) : c.name] == ["was", "fluentd"] &&
      jsondecode(aws_ecs_task_definition.app[0].container_definitions)[0].logConfiguration ==
      { logDriver = "awsfirelens", options = { log-driver-buffer-limit = "10000" } } &&
      output.was_environment.LOGGING_STRUCTURED_FORMAT_CONSOLE == "logstash" &&
      !anytrue([for s in jsondecode(aws_ecs_task_definition.app[0].container_definitions)[0].secrets : startswith(s.name, "MONGO_LOG_")])
    )
    error_message = "The WAS must stay the first container, log JSON through FireLens with a bounded buffer, and never receive the log account."
  }

  assert {
    condition = jsondecode(aws_ecs_task_definition.app[0].container_definitions)[1] == {
      name                  = "fluentd"
      image                 = "${data.aws_ecr_repository.log_forwarder[0].repository_url}@${data.aws_ecr_image.log_forwarder[0].image_digest}"
      essential             = false
      memory                = 160
      user                  = "0"
      restartPolicy         = { enabled = true }
      firelensConfiguration = { type = "fluentd", options = { config-file-type = "file", config-file-value = "/fluentd/etc/extra.conf" } }
      environment = [
        { name = "MONGO_LOG_HOST", value = "10.42.3.40" },
        { name = "MONGO_LOG_PORT", value = "27017" },
        { name = "MONGO_LOG_DB", value = "aiops" },
      ]
      secrets = [
        { name = "MONGO_LOG_USER", valueFrom = "${data.aws_secretsmanager_secret.was[0].arn}:MONGO_LOG_USER::" },
        { name = "MONGO_LOG_PASSWORD", valueFrom = "${data.aws_secretsmanager_secret.was[0].arn}:MONGO_LOG_PASSWORD::" },
      ]
      logConfiguration = { logDriver = "json-file", options = { max-size = "10m", max-file = "3" } }
    }
    error_message = "The forwarder must be a restartable, non-essential FireLens container that alone reads the log account."
  }

  assert {
    condition     = contains(jsondecode(aws_iam_role_policy.was_execution[0].policy).Statement[*].Resource, data.aws_ecr_repository.log_forwarder[0].arn)
    error_message = "The execution role must be able to pull the forwarder image."
  }

  # 1894 MiB는 t3.small이 ECS에 등록하는 메모리의 추정치(실측 아님), 128 MiB는 같은 호스트의 cAdvisor 몫이다.
  assert {
    condition = (
      tonumber(aws_ecs_task_definition.app[0].memory) >= 768 + 87 &&
      tonumber(aws_ecs_task_definition.app[0].memory) * 2 <= 1894 - 128 &&
      alltrue([for host in aws_launch_template.ecs_host : host.instance_type == "t3.small"])
    )
    error_message = "Two tasks with the forwarder must fit on one t3.small host without shrinking the WAS."
  }
}

run "db_url_from_terraform_pgbouncer" {
  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "bd365270a55412ca3e98cc649c9e533381b5ed20"
    expected_image_digest        = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    app_health_path              = "/healthz"
    app_port                     = 8080
    was_db_url                   = "jdbc:postgresql://10.42.3.10:6432/tripadvisor"
    was_db_direct_url            = "jdbc:postgresql://10.42.3.20:5432/tripadvisor"
  }

  assert {
    condition = (
      [for e in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).environment : "${e.name}=${e.value}"] ==
      ["SERVER_PORT=8080", "DB_URL=jdbc:postgresql://10.42.3.10:6432/tripadvisor", "DB_DIRECT_URL=jdbc:postgresql://10.42.3.20:5432/tripadvisor"]
    )
    error_message = "Terraform-managed PgBouncer and PostgreSQL addresses must reach the container as plain DB_URL and DB_DIRECT_URL."
  }

  assert {
    condition = (
      toset([for s in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).secrets : s.name]) ==
      toset(["DB_USERNAME", "DB_PASSWORD", "JWT_SECRET", "DATA_GO_KR_SERVICE_KEY"]) &&
      alltrue([for s in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).secrets :
        s.valueFrom == "${data.aws_secretsmanager_secret.was[0].arn}:${s.name}::"
      ])
    )
    error_message = "DB_URL must leave the secret list while the other four keys still come from the WAS secret."
  }
}

run "redis_settings_from_terraform_redis" {
  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "bd365270a55412ca3e98cc649c9e533381b5ed20"
    expected_image_digest        = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    app_health_path              = "/healthz"
    app_port                     = 8080
    was_db_url                   = "jdbc:postgresql://10.42.3.10:6432/tripadvisor"
    was_redis_endpoint           = { host = "10.42.3.30", port = 6379 }
  }

  assert {
    condition = (
      [for e in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).environment : "${e.name}=${e.value}"] ==
      ["SERVER_PORT=8080", "DB_URL=jdbc:postgresql://10.42.3.10:6432/tripadvisor", "REDIS_HOST=10.42.3.30", "REDIS_PORT=6379"]
    )
    error_message = "The Terraform-managed Redis address must reach the container as plain REDIS_HOST and REDIS_PORT."
  }

  assert {
    condition = (
      toset([for s in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).secrets : s.name]) ==
      toset(["DB_USERNAME", "DB_PASSWORD", "JWT_SECRET", "DATA_GO_KR_SERVICE_KEY", "REDIS_PASSWORD"]) &&
      alltrue([for s in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).secrets :
        s.valueFrom == "${data.aws_secretsmanager_secret.was[0].arn}:${s.name}::"
      ])
    )
    error_message = "With Redis, REDIS_PASSWORD must come from the WAS secret as a reference."
  }
}

run "temporary_was_ignores_db_url" {
  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "temporary-was-v1"
    was_db_url                   = "jdbc:postgresql://10.42.3.10:6432/tripadvisor"
    was_db_direct_url            = "jdbc:postgresql://10.42.3.20:5432/tripadvisor"
    was_redis_endpoint           = { host = "10.42.3.30", port = 6379 }
  }

  assert {
    condition = (
      [for e in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).environment : "${e.name}=${e.value}"] == ["PORT=8081"] &&
      try(one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).secrets, null) == null
    )
    error_message = "An unreviewed WAS image must not receive DB or Redis settings."
  }
}

run "db_read_url_for_reviewed_was" {
  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "bd365270a55412ca3e98cc649c9e533381b5ed20"
    expected_image_digest        = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    app_health_path              = "/healthz"
    app_port                     = 8080
    was_db_url                   = "jdbc:postgresql://10.42.3.40:6432/tripadvisor"
    was_db_read_url              = "jdbc:postgresql://10.42.3.40:5433/tripadvisor"
  }

  assert {
    condition = (
      [for e in one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).environment : "${e.name}=${e.value}"] ==
      ["SERVER_PORT=8080", "DB_URL=jdbc:postgresql://10.42.3.40:6432/tripadvisor", "DB_READ_URL=jdbc:postgresql://10.42.3.40:5433/tripadvisor"]
    )
    error_message = "The read address must reach the container as a plain DB_READ_URL."
  }
}

run "temporary_was_ignores_db_read_url" {
  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "temporary-was-v1"
    was_db_read_url              = "jdbc:postgresql://10.42.3.40:5433/tripadvisor"
  }

  assert {
    condition     = one(jsondecode(aws_ecs_task_definition.app[0].container_definitions)).environment[*].name == ["PORT"]
    error_message = "An unreviewed WAS image must not receive the read address."
  }
}

run "reject_db_read_url_with_parameters" {
  command = plan
  module {
    source = "../modules/compute"
  }
  variables {
    was_db_read_url = "jdbc:postgresql://10.42.3.40:5433/tripadvisor?sslmode=require"
  }
  expect_failures = [var.was_db_read_url]
}

run "reject_db_url_without_host" {
  command = plan
  module {
    source = "../modules/compute"
  }
  variables {
    was_db_url = "jdbc:postgresql://:6432/tripadvisor"
  }
  expect_failures = [var.was_db_url]
}

run "reject_db_direct_url_with_parameters" {
  command = plan
  module {
    source = "../modules/compute"
  }
  variables {
    was_db_direct_url = "jdbc:postgresql://10.42.3.20:5432/tripadvisor?sslmode=require"
  }
  expect_failures = [var.was_db_direct_url]
}

run "reject_db_url_with_credentials" {
  command = plan
  module {
    source = "../modules/compute"
  }
  variables {
    was_db_url = "jdbc:postgresql://u:p@10.42.3.10:6432/tripadvisor"
  }
  expect_failures = [var.was_db_url]
}

run "reject_db_url_with_parameters" {
  command = plan
  module {
    source = "../modules/compute"
  }
  variables {
    was_db_url = "jdbc:postgresql://10.42.3.10:6432/tripadvisor?sslmode=require"
  }
  expect_failures = [var.was_db_url]
}

run "cutover_after_certificate_issued" {
  module {
    source = "../modules/compute"
  }
  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "bd365270a55412ca3e98cc649c9e533381b5ed20ced22ca68c12c5001b05b020"
    expected_image_digest        = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    app_health_path              = "/healthz"
    app_port                     = 8080
    was_https_enabled            = true
  }
  assert {
    condition = (
      output.https_host == "jihodoo.shop" &&
      one(data.aws_acm_certificate.was[0].statuses) == "ISSUED" &&
      aws_lb_listener.https[0].port == 443 && aws_lb_listener.https[0].protocol == "HTTPS" &&
      aws_lb_listener.https[0].certificate_arn == data.aws_acm_certificate.was[0].arn &&
      one(aws_lb_listener.https[0].default_action).target_group_arn == aws_lb_target_group.app[0].arn &&
      one(one(aws_lb_listener.http[0].default_action).redirect).host == output.https_host &&
      one(one(aws_lb_listener.http[0].default_action).redirect).protocol == "HTTPS" &&
      length(aws_lb_listener_rule.health) == 1 && !data.aws_route53_zone.was[0].private_zone &&
      aws_route53_record.was[0].name == output.https_host && !aws_route53_record.was[0].allow_overwrite &&
      aws_route53_record.was[0].type == "A" &&
      aws_route53_record.was[0].zone_id == "Z1234567890" &&
      one(aws_route53_record.was[0].alias).name == output.alb_dns_name &&
      one(aws_route53_record.was[0].alias).zone_id == "ZALB123" &&
      one(aws_route53_record.was[0].alias).evaluate_target_health
    )
    error_message = "Only an issued certificate can enable the public ALB alias, HTTPS listener and canonical HTTP redirect."
  }
}

run "reject_changed_digest" {
  command = plan

  module {
    source = "../modules/compute"
  }

  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "bd365270a55412ca3e98cc649c9e533381b5ed20"
    expected_image_digest        = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    app_port                     = 8080
    app_health_path              = "/healthz"
  }

  expect_failures = [data.aws_ecr_image.app[0]]
}

run "cadvisor_on_ecs_hosts" {
  command = plan
  module {
    source = "../modules/compute"
  }
  variables {
    existing_ecr_repository_name  = "tripadvisor/was-api"
    app_image_tag                 = "temporary-was-v1"
    monitoring_security_group_ids = ["sg-00000000000000003"]
    cadvisor = {
      cadvisor = { image = "gcr.io/cadvisor/cadvisor@sha256:5555", port = 9101, options = "--volume /sys:/sys:ro", args = "--port=9101" }
    }
  }

  assert {
    condition = length(aws_launch_template.ecs_host) == 2 && alltrue([for host in aws_launch_template.ecs_host :
      one(host.tag_specifications).tags.MetricsRole == "ecs-host" &&
      one(host.tag_specifications).tags.MetricsTargets == "cadvisor:9101" &&
      strcontains(base64decode(host.user_data), "echo 'ECS_RESERVED_MEMORY=128' >> /etc/ecs/ecs.config") &&
      strcontains(base64decode(host.user_data), "--security-opt no-new-privileges --volume /sys:/sys:ro gcr.io/cadvisor/cadvisor@sha256:5555 --port=9101\n") &&
      strcontains(base64decode(host.user_data), "systemctl enable --now --no-block aiops-cadvisor-exporter.service")
    ])
    error_message = "Both ECS host groups must run cAdvisor and carry its metrics tags."
  }

  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.ecs_host_cadvisor) == 1 &&
      aws_vpc_security_group_ingress_rule.ecs_host_cadvisor[0].referenced_security_group_id == "sg-00000000000000003" &&
      aws_vpc_security_group_ingress_rule.ecs_host_cadvisor[0].cidr_ipv4 == null &&
      aws_vpc_security_group_ingress_rule.ecs_host_cadvisor[0].from_port == 9101 &&
      aws_vpc_security_group_ingress_rule.ecs_host_cadvisor[0].to_port == 9101 &&
      aws_vpc_security_group_egress_rule.monitoring_to_ecs_host_cadvisor[0].security_group_id == "sg-00000000000000003"
    )
    error_message = "Only the monitoring security group may reach cAdvisor on the ECS hosts."
  }
}

run "no_cadvisor_leaves_ecs_hosts_unchanged" {
  command = plan
  module {
    source = "../modules/compute"
  }
  variables {
    existing_ecr_repository_name = "tripadvisor/was-api"
    app_image_tag                = "temporary-was-v1"
  }

  # 한 바이트라도 달라지면 launch template 새 버전이 생긴다.
  assert {
    condition = alltrue([for host in aws_launch_template.ecs_host :
      base64decode(host.user_data) == "#!/bin/bash\necho 'ECS_CLUSTER=aiops-was' >> /etc/ecs/ecs.config\necho 'ECS_AWSVPC_BLOCK_IMDS=true' >> /etc/ecs/ecs.config" &&
      one(host.tag_specifications).tags == tomap({ Name = "aiops-ecs-host" })
    ])
    error_message = "Without cAdvisor the ECS hosts must keep their user data and tags."
  }
}

run "reject_https_without_reviewed_release" {
  command = plan
  module {
    source = "../modules/compute"
  }
  variables {
    was_https_enabled = true
  }
  expect_failures = [output.https_host]
}

run "reject_invalid_secret_name" {
  command = plan
  module {
    source = "../modules/compute"
  }
  variables {
    was_secret_name = "not a secret name"
  }
  expect_failures = [var.was_secret_name]
}
