mock_provider "aws" {
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
  }
}

variables {
  name       = "aiops"
  account_id = "123456789012"
  region     = "ap-northeast-2"
  release = {
    tag = "14275fde1d58c363a0cb4c2193a7d392acafc3b1"
    digests = {
      for image in ["alertmanager", "grafana", "mongodb", "nginx", "pgbouncer", "postgres", "prometheus", "redis"] :
      image => "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    }
  }
  targets = {
    monitoring = {
      instance_id  = "i-0123456789abcdef0"
      project_name = "aiops-monitoring"
      compose_file = "/opt/aiops-monitoring/compose.yaml"
      services     = { prometheus = "prometheus", alertmanager = "alertmanager", grafana = "grafana" }
    }
  }
}

run "repositories_before_the_first_release" {
  command = plan

  module {
    source = "../modules/dockersource"
  }

  variables {
    manage_repositories = true
    release             = null
  }

  assert {
    condition = (
      length(aws_ecr_repository.image) == 8 &&
      aws_ecr_repository.image["postgres"].name == "dockersource/postgres" &&
      length(data.aws_ecr_image.release) == 0 &&
      length(aws_ssm_association.rollout) == 0
    )
    error_message = "The publisher repositories can be provisioned before any images or deployment targets exist."
  }
}

run "roll_out_published_images_to_the_selected_host" {
  module {
    source = "../modules/dockersource"
  }

  assert {
    condition = (
      length(aws_ecr_repository.image) == 0 &&
      length(data.aws_ecr_image.release) == 8 &&
      data.aws_ecr_image.release["grafana"].image_tag == var.release.tag &&
      one(one(aws_ssm_association.rollout["monitoring"].targets).values) == "i-0123456789abcdef0" &&
      strcontains(aws_ssm_document.rollout["monitoring"].content, "/dockersource/grafana@${var.release.digests.grafana}") &&
      !strcontains(aws_ssm_document.rollout["monitoring"].content, "/dockersource/postgres@")
    )
    error_message = "The rollout must pin the reviewed images and only configure services on the selected host."
  }
}

run "reject_a_tag_with_a_changed_digest" {
  command = plan

  module {
    source = "../modules/dockersource"
  }

  variables {
    release = {
      tag     = var.release.tag
      digests = merge(var.release.digests, { grafana = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" })
    }
  }

  expect_failures = [data.aws_ecr_image.release["grafana"]]
}
