locals {
  images   = toset(["alertmanager", "grafana", "mongodb", "nginx", "pgbouncer", "postgres", "prometheus", "redis"])
  registry = "${var.account_id}.dkr.ecr.${var.region}.amazonaws.com"
  rollouts = var.release == null ? {} : var.targets
}

resource "aws_ecr_repository" "image" {
  for_each = var.manage_repositories ? local.images : toset([])

  name                 = "dockersource/${each.key}"
  image_tag_mutability = "MUTABLE"

  lifecycle {
    prevent_destroy = true
  }
}

data "aws_ecr_image" "release" {
  for_each = var.release == null ? toset([]) : local.images

  repository_name = var.manage_repositories ? aws_ecr_repository.image[each.key].name : "dockersource/${each.key}"
  image_tag       = var.release.tag

  lifecycle {
    precondition {
      condition     = length(var.targets) > 0
      error_message = "Configure at least one DockerSource deployment target before selecting a release."
    }

    postcondition {
      condition     = self.image_digest == var.release.digests[each.key]
      error_message = "The published ${each.key} image does not match the reviewed DockerSource digest."
    }
  }
}

locals {
  rollout_scripts = {
    for target, config in local.rollouts : target => replace(templatefile("${path.module}/rollout.sh.tftpl", {
      compose_file = config.compose_file
      compose_dir  = dirname(config.compose_file)
      project_name = config.project_name
      services     = join(" ", sort(keys(config.services)))
      region       = var.region
      registry     = local.registry
      image_override = jsonencode({
        services = {
          for service, image in config.services : service => {
            image = "${local.registry}/dockersource/${image}@${data.aws_ecr_image.release[image].image_digest}"
          } if contains(local.images, image)
        }
      })
    }), "\r\n", "\n")
  }
}

resource "aws_ssm_document" "rollout" {
  for_each = local.rollout_scripts

  # A changed rollout gets a new association, so Terraform waits for this execution.
  name          = "${var.name}-ds-${each.key}-${substr(sha256(jsonencode([var.targets[each.key].instance_id, each.value])), 0, 16)}"
  document_type = "Command"
  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Run the reviewed DockerSource release on a prepared EC2 host."
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "deployDockerSource"
      inputs = {
        timeoutSeconds = "900"
        runCommand     = split("\n", each.value)
      }
    }]
  })

  lifecycle {
    precondition {
      condition     = alltrue([for image in values(var.targets[each.key].services) : contains(local.images, image)])
      error_message = "Every targeted Compose service must map to one of the eight DockerSource images."
    }
  }
}

resource "aws_ssm_association" "rollout" {
  for_each = local.rollouts

  name                             = aws_ssm_document.rollout[each.key].name
  wait_for_success_timeout_seconds = 1020

  targets {
    key    = "InstanceIds"
    values = [each.value.instance_id]
  }
}
