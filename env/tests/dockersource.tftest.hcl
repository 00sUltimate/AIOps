mock_provider "aws" {
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
  }
}

variables {
  name       = "aiops"
  account_id = "123456789012"
  region     = "ap-northeast-2"
  release_tags = {
    for i, image in ["alertmanager", "grafana", "mongodb", "nginx", "pgbouncer", "postgres", "prometheus", "redis"] :
    image => format("%040x", i + 1)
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

run "skip_lookup_and_rollout_without_release_tags" {
  command = plan

  module {
    source = "../modules/dockersource"
  }

  variables {
    release_tags = null
  }

  assert {
    condition = (
      length(data.aws_ecr_image.release) == 0 &&
      length(aws_ssm_association.rollout) == 0
    )
    error_message = "No ECR lookup or SSM rollout should be planned without release tags."
  }
}

run "roll_out_published_images_to_the_selected_host" {
  module {
    source = "../modules/dockersource"
  }

  assert {
    condition = (
      length(data.aws_ecr_image.release) == 8 &&
      alltrue([for image, release in data.aws_ecr_image.release :
        release.repository_name == "tripadvisor/${image}" &&
        release.registry_id == var.account_id &&
        release.image_tag == var.release_tags[image]
      ]) &&
      one(one(aws_ssm_association.rollout["monitoring"].targets).values) == "i-0123456789abcdef0" &&
      strcontains(aws_ssm_document.rollout["monitoring"].content, "/tripadvisor/grafana@${output.release.digests.grafana}") &&
      !strcontains(aws_ssm_document.rollout["monitoring"].content, "/tripadvisor/postgres@")
    )
    error_message = "The rollout must look up each image by its own commit tag and pin only the target's services by digest."
  }
}

run "reject_a_release_without_targets" {
  command = plan

  module {
    source = "../modules/dockersource"
  }

  variables {
    targets = {}
  }

  expect_failures = [data.aws_ecr_image.release]
}

run "reject_a_floating_tag" {
  command = plan

  module {
    source = "../modules/dockersource"
  }

  variables {
    release_tags = {
      for image in ["alertmanager", "grafana", "mongodb", "nginx", "pgbouncer", "postgres", "prometheus", "redis"] :
      image => image == "grafana" ? "latest" : format("%040x", 1)
    }
  }

  expect_failures = [var.release_tags]
}

run "reject_an_incomplete_release" {
  command = plan

  module {
    source = "../modules/dockersource"
  }

  variables {
    release_tags = {
      for image in ["alertmanager", "grafana", "mongodb", "nginx", "pgbouncer", "prometheus", "redis"] :
      image => format("%040x", 1)
    }
  }

  expect_failures = [var.release_tags]
}

run "reject_a_missing_digest_for_an_image_outside_the_targets" {
  command = plan

  module {
    source = "../modules/dockersource"
  }

  override_data {
    target = data.aws_ecr_image.release["postgres"]
    values = { image_digest = "invalid" }
  }

  expect_failures = [data.aws_ecr_image.release["postgres"]]
}
