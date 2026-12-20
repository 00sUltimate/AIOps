mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }

  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }

  mock_data "aws_ecr_repository" {
    defaults = { repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/was-api" }
  }

  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
  }

  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }

  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/aiops-was/0123456789abcdef" }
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
      aws_ecr_repository.app[0].name == "aiops-was" && output.alb_dns_name == null &&
      length(aws_ecs_service.app) == 0 && length(aws_autoscaling_group.ecs) == 0 && length(aws_lb.app) == 0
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

  assert {
    condition = (
      aws_autoscaling_group.ecs["primary"].desired_capacity == 1 &&
      aws_autoscaling_group.ecs["primary"].vpc_zone_identifier == toset([var.primary_app_subnet_id]) &&
      aws_autoscaling_group.ecs["scale-out"].min_size == 0 &&
      aws_autoscaling_group.ecs["scale-out"].desired_capacity == 0 &&
      aws_autoscaling_group.ecs["scale-out"].vpc_zone_identifier == toset([var.scale_out_app_subnet_id]) &&
      !one(aws_launch_template.ecs_host[0].network_interfaces).associate_public_ip_address &&
      one(aws_launch_template.ecs_host[0].iam_instance_profile).name == var.app_instance_profile_name &&
      aws_iam_role_policy_attachment.ecs_host[0].role == var.app_instance_role_name
    )
    error_message = "ECS workers must stay private, reuse the app instance profile, and launch only one initial EC2 in the primary AZ."
  }

  assert {
    condition = (
      aws_lb.app[0].subnets == var.public_subnet_ids &&
      contains(aws_lb.app[0].security_groups, var.alb_security_group_id) &&
      aws_lb_listener.http[0].port == 80 &&
      aws_lb_target_group.app[0].target_type == "ip" && aws_lb_target_group.app[0].port == var.app_port &&
      one(aws_lb_target_group.app[0].health_check).path == "/health" &&
      one(aws_ecs_service.app[0].load_balancer).target_group_arn == aws_lb_target_group.app[0].arn &&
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
  }

  expect_failures = [data.aws_ecr_image.app[0]]
}
