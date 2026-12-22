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
