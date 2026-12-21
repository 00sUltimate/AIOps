mock_provider "aws" {
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }

  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
}

variables {
  name          = "aiops"
  vpc_id        = "vpc-0123456789abcdef0"
  app_subnet_id = "subnet-0123456789abcdef0"
  alb_dns_name  = null

  # 임시 WAS 경로는 로컬 terraform.tfvars의 /healthz와 별도로 검증한다.
  app_health_path = "/health"
}

run "monitoring_is_opt_in" {
  command = plan

  module {
    source = "../modules/observability"
  }

  assert {
    condition = (
      length(aws_instance.monitoring) == 0 &&
      length(aws_iam_instance_profile.monitoring) == 0 &&
      length(aws_security_group.monitoring) == 0 &&
      output.instance_id == null && output.probe_url == null
    )
    error_message = "Observability must stay disabled unless explicitly enabled."
  }
}

run "monitoring_requires_the_was_alb" {
  command = plan

  module {
    source = "../modules/observability"
  }

  variables {
    enabled = true
  }

  expect_failures = [aws_instance.monitoring[0]]
}

run "private_monitoring_probes_was_through_alb" {
  module {
    source = "../modules/observability"
  }

  variables {
    enabled      = true
    alb_dns_name = "was-example.ap-northeast-2.elb.amazonaws.com"
  }

  assert {
    condition = (
      aws_instance.monitoring[0].subnet_id == var.app_subnet_id &&
      !aws_instance.monitoring[0].associate_public_ip_address &&
      one(aws_instance.monitoring[0].root_block_device).encrypted &&
      aws_instance.monitoring[0].iam_instance_profile == aws_iam_instance_profile.monitoring[0].name &&
      aws_iam_role_policy_attachment.monitoring_ssm[0].role == aws_iam_instance_profile.monitoring[0].role &&
      aws_iam_role_policy_attachment.monitoring_ssm[0].policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    )
    error_message = "The monitoring EC2 must stay in the app private subnet and use its own Session Manager permissions."
  }

  assert {
    condition = (
      output.probe_url == "http://was-example.ap-northeast-2.elb.amazonaws.com/health" &&
      strcontains(local.bootstrap, output.probe_url) &&
      strcontains(local.bootstrap, "127.0.0.1:3000:3000") &&
      strcontains(local.bootstrap, "aiops-blackbox:9115") &&
      strcontains(local.bootstrap, "http://aiops-prometheus:9090")
    )
    error_message = "Use the Compute ALB as the probe target and expose Grafana only on the monitoring host's loopback interface."
  }
}

run "probe_tripadvisor_health" {
  module {
    source = "../modules/observability"
  }

  variables {
    enabled         = true
    alb_dns_name    = "was-example.ap-northeast-2.elb.amazonaws.com"
    app_health_path = "/healthz"
  }

  assert {
    condition     = output.probe_url == "http://was-example.ap-northeast-2.elb.amazonaws.com/healthz" && strcontains(local.bootstrap, output.probe_url)
    error_message = "The probe must use the same health endpoint as the WAS load balancer."
  }
}
