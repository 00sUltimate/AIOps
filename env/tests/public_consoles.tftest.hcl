mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_region" {
    defaults = { name = "ap-northeast-2" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_acm_certificate" {
    defaults = { arn = "arn:aws:acm:ap-northeast-2:123456789012:certificate/01234567-89ab-cdef-0123-456789abcdef" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/aiops-was-execution" }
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
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:listener/app/aiops-was/0123456789abcdef/0123456789abcdef" }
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

mock_provider "aws" {
  alias = "us_east_1"
}

variables {
  # 모듈 직접 실행용
  name              = "aiops"
  region            = "ap-northeast-2"
  vpc_id            = "vpc-0123456789abcdef0"
  app_subnet_id     = "subnet-0123456789abcdef0"
  security_group_id = "sg-0123456789abcdef0"

  # env 루트 실행용
  aws_account_id                = "123456789012"
  network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
  app_image_tag                 = null
  app_port                      = 8080
  app_health_path               = "/healthz"
  existing_ecr_repository_name  = "tripadvisor/was-api"
  was_release = {
    tag    = "0123456789abcdef0123456789abcdef01234567"
    digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  }
  mongodb_image_digest = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
  observability_images = {
    prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
    alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
    grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
  }
  core_image_digest       = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
  public_consoles_enabled = true
}

override_data {
  target = data.aws_ecr_repository.this["prometheus"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/prometheus"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/prometheus"
  }
}

override_data {
  target = data.aws_ecr_repository.this["grafana"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/grafana"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/grafana"
  }
}

override_data {
  target = module.observability.data.aws_ecr_repository.this["prometheus"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/prometheus"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/prometheus"
  }
}

override_data {
  target = module.observability.data.aws_ecr_repository.this["grafana"]
  values = {
    arn            = "arn:aws:ecr:ap-northeast-2:123456789012:repository/tripadvisor/grafana"
    repository_url = "123456789012.dkr.ecr.ap-northeast-2.amazonaws.com/tripadvisor/grafana"
  }
}

run "env_publishes_the_consoles" {
  command = plan

  assert {
    condition = (
      { for name, console in local.public_consoles : name => "${console.port} ${console.health_path} ${console.priority} ${join(",", console.methods)}" } == {
        grafana    = "3000 /api/health 100 "
        prometheus = "9090 /-/healthy 110 "
        core       = "8080 /actuator/health 120 GET"
      } &&
      toset(output.consoles) == toset(["grafana.jihodoo.shop", "prometheus.jihodoo.shop", "core.jihodoo.shop"]) &&
      length(setsubtract(["alb_to_grafana", "alb_to_prometheus", "alb_to_core"], module.common.internal_connections)) == 0
    )
    error_message = "The toggle must publish the three consoles and open the ALB to them."
  }
}

run "env_publishes_nothing_by_default" {
  command = plan

  variables {
    public_consoles_enabled = false
  }

  assert {
    condition = (
      length(local.public_consoles) == 0 && output.consoles == null &&
      length([for name in module.common.internal_connections : name if startswith(name, "alb_to_")]) == 1
    )
    error_message = "Without the toggle no console may be published and the ALB may reach only the WAS."
  }
}

run "reject_consoles_without_core" {
  command = plan

  variables {
    core_image_digest = null
  }

  expect_failures = [var.public_consoles_enabled]
}

run "reject_consoles_without_reviewed_release" {
  command = plan

  variables {
    was_release = null
  }

  expect_failures = [var.public_consoles_enabled]
}

run "reject_consoles_without_https" {
  command = plan

  variables {
    was_https_enabled = false
  }

  expect_failures = [var.public_consoles_enabled]
}

# 규칙이 어느 보안 그룹에 붙는지는 ID 가 정해진 뒤에만 볼 수 있어 mock 에 적용한다.
run "common_opens_exactly_three_connections" {
  module {
    source = "../modules/common"
  }

  variables {
    monitoring_enabled      = true
    core_enabled            = true
    mongodb_enabled         = true
    public_consoles_enabled = true
  }

  assert {
    condition = (
      toset([for name, rule in aws_vpc_security_group_ingress_rule.internal : "${name} ${rule.from_port}-${rule.to_port}" if startswith(name, "alb_to_")]) ==
      toset(["alb_to_app 8080-8080", "alb_to_grafana 3000-3000", "alb_to_prometheus 9090-9090", "alb_to_core 8080-8080"]) &&
      alltrue([
        for name, destination in { alb_to_grafana = "monitoring", alb_to_prometheus = "monitoring", alb_to_core = "core" } :
        aws_vpc_security_group_ingress_rule.internal[name].security_group_id == aws_security_group.this[destination].id &&
        aws_vpc_security_group_ingress_rule.internal[name].referenced_security_group_id == aws_security_group.this["alb"].id &&
        aws_vpc_security_group_egress_rule.internal[name].security_group_id == aws_security_group.this["alb"].id
      ])
    )
    error_message = "Publishing the consoles must add exactly the three ALB connections."
  }
}

run "grafana_listens_for_the_alb" {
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
    grafana_root_url = "https://grafana.jihodoo.shop/"
  }

  assert {
    condition = (
      regexall("--publish ([^ ]+)", aws_instance.monitoring[0].user_data)[*][0] == tolist(["3000:3000", "9090:9090"]) &&
      alltrue([
        for option in ["GF_SERVER_ROOT_URL=https://grafana.jihodoo.shop/", "GF_SECURITY_COOKIE_SECURE=true", "GF_METRICS_ENABLED=false"] :
        strcontains(one(regexall("(?m)^ExecStart=/usr/bin/docker run --rm --name grafana .*$", aws_instance.monitoring[0].user_data)), " --env ${option} ")
      ])
    )
    error_message = "A public root URL must publish Grafana to the ALB with secure cookies and no open metrics."
  }
}

run "grafana_stays_on_loopback_by_default" {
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
  }

  assert {
    condition = (
      regexall("--publish ([^ ]+)", aws_instance.monitoring[0].user_data)[*][0] == tolist(["127.0.0.1:3000:3000", "9090:9090"]) &&
      !strcontains(aws_instance.monitoring[0].user_data, "GF_SERVER_ROOT_URL") &&
      !strcontains(aws_instance.monitoring[0].user_data, "GF_SECURITY_COOKIE_SECURE") &&
      !strcontains(aws_instance.monitoring[0].user_data, "GF_METRICS_ENABLED")
    )
    error_message = "Without a public root URL Grafana must stay on loopback with no public settings."
  }
}

run "consoles_on_the_alb" {
  module {
    source = "../modules/compute"
  }

  variables {
    public_subnet_ids         = ["subnet-00000000000000001", "subnet-00000000000000002"]
    primary_app_subnet_id     = "subnet-00000000000000003"
    scale_out_app_subnet_id   = "subnet-00000000000000004"
    alb_security_group_id     = "sg-00000000000000001"
    app_security_group_id     = "sg-00000000000000002"
    app_instance_profile_name = "aiops-app-ssm"
    app_instance_role_name    = "aiops-app-ssm"
    app_image_tag             = "0123456789abcdef0123456789abcdef01234567"
    expected_image_digest     = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    was_https_enabled         = true
    consoles = {
      grafana = { ip = "10.42.16.10", port = 3000, health_path = "/api/health", priority = 100 }
      core    = { ip = "10.42.16.11", port = 8080, health_path = "/actuator/health", priority = 120, methods = ["GET"] }
    }
  }

  override_data {
    target = data.aws_route53_zone.was[0]
    values = { zone_id = "Z1234567890" }
  }

  # mock 기본값은 대상 그룹 ARN 이 모두 같아, 뒤바뀐 연결을 잡으려면 한쪽을 다르게 준다.
  override_resource {
    target = aws_lb_target_group.console["core"]
    values = { arn = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:targetgroup/con-core/0123456789abcde0" }
  }

  assert {
    condition = alltrue([
      for name, console in var.consoles :
      aws_lb_target_group.console[name].target_type == "ip" && aws_lb_target_group.console[name].port == console.port &&
      one(aws_lb_target_group.console[name].health_check).path == console.health_path &&
      aws_lb_target_group_attachment.console[name].target_id == console.ip && aws_lb_target_group_attachment.console[name].port == console.port &&
      aws_lb_target_group_attachment.console[name].target_group_arn == aws_lb_target_group.console[name].arn &&
      aws_lb_listener_rule.console[name].listener_arn == aws_lb_listener.https[0].arn &&
      aws_lb_listener_rule.console[name].priority == console.priority &&
      one(aws_lb_listener_rule.console[name].action).target_group_arn == aws_lb_target_group.console[name].arn &&
      flatten([for condition in aws_lb_listener_rule.console[name].condition : [for host in condition.host_header : tolist(host.values)]]) == ["${name}.jihodoo.shop"] &&
      aws_route53_record.console[name].name == "${name}.jihodoo.shop" && aws_route53_record.console[name].type == "A" &&
      one(aws_route53_record.console[name].alias).name == aws_lb.app[0].dns_name
    ])
    error_message = "Every console needs its own target group, address, host rule and alias record."
  }

  assert {
    condition = (
      flatten([for condition in aws_lb_listener_rule.console["core"].condition : [for method in condition.http_request_method : tolist(method.values)]]) == ["GET"] &&
      length(aws_lb_listener_rule.console["grafana"].condition) == 1
    )
    error_message = "Only the console that lists methods may be limited to them."
  }

  assert {
    condition = (
      aws_lb_listener_rule.console_redirect[0].listener_arn == aws_lb_listener.http[0].arn &&
      aws_lb_listener_rule.console_redirect[0].priority == 20 &&
      one(one(aws_lb_listener_rule.console_redirect[0].action).redirect).host == "#{host}" &&
      one(one(aws_lb_listener_rule.console_redirect[0].action).redirect).protocol == "HTTPS" &&
      flatten([for condition in aws_lb_listener_rule.console_redirect[0].condition : [for host in condition.host_header : sort(tolist(host.values))]]) == ["core.jihodoo.shop", "grafana.jihodoo.shop"]
    )
    error_message = "Plain HTTP on a console host must redirect to HTTPS on the same host."
  }
}
