variable "github_actions" {
  description = "Opt in only after reviewing the two IAM policies and protecting both GitHub environments."
  type = object({
    account_id        = string
    plan_policy_arn   = string
    apply_policy_arn  = string
    create_provider   = optional(bool, false)
    immutable_subject = optional(bool, true)
  })
  default = null

  validation {
    condition = var.github_actions == null ? true : (
      can(regex("^[0-9]{12}$", var.github_actions.account_id)) &&
      var.github_actions.plan_policy_arn != var.github_actions.apply_policy_arn &&
      alltrue([for arn in [var.github_actions.plan_policy_arn, var.github_actions.apply_policy_arn] :
        startswith(arn, "arn:aws:iam::${var.github_actions.account_id}:policy/aiops-")
      ])
    )
    error_message = "Use separate, reviewed aiops-* customer policy ARNs in the project account."
  }
}

locals {
  issuer = "token.actions.githubusercontent.com"
  oidc_roles = var.github_actions == null ? {} : {
    plan  = var.github_actions.plan_policy_arn
    apply = var.github_actions.apply_policy_arn
  }
  repo_subject    = try(var.github_actions.immutable_subject, true) ? "00sUltimate@366810753/AIOps@1495640911" : "00sUltimate/AIOps"
  need_oidc       = var.github_actions != null || var.loadtest_bucket_name != null
  create_provider = try(var.github_actions.create_provider, var.loadtest_create_provider)
  provider_arn = !local.need_oidc ? null : (
    local.create_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
  )
}

resource "aws_iam_openid_connect_provider" "github" {
  count          = local.need_oidc && local.create_provider ? 1 : 0
  url            = "https://${local.issuer}"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = local.need_oidc && !local.create_provider ? 1 : 0
  url   = "https://${local.issuer}"

  lifecycle {
    postcondition {
      condition     = contains(self.client_id_list, "sts.amazonaws.com")
      error_message = "The existing GitHub OIDC provider must include the STS audience."
    }
  }
}

resource "aws_iam_role" "github" {
  for_each = local.oidc_roles
  name     = "aiops-terraform-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = local.provider_arn }
      Condition = {
        StringEquals = {
          "${local.issuer}:aud" = "sts.amazonaws.com"
          "${local.issuer}:sub" = "repo:${local.repo_subject}:environment:aiops-${each.key}"
        }
      }
    }]
  })
}

# Provisioning permissions are reviewed separately from the remote state permissions.
resource "aws_iam_role_policy_attachment" "infrastructure" {
  for_each   = local.oidc_roles
  role       = aws_iam_role.github[each.key].name
  policy_arn = each.value
}

resource "aws_iam_role_policy" "backend" {
  for_each = local.oidc_roles
  name     = "aiops-state"
  role     = aws_iam_role.github[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.state.arn
      },
      {
        Effect   = "Allow"
        Action   = each.key == "plan" ? ["s3:GetObject"] : ["s3:GetObject", "s3:PutObject"]
        Resource = "${aws_s3_bucket.state.arn}/aiops/terraform.tfstate"
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:DeleteItem"]
        Resource = aws_dynamodb_table.lock.arn
      }
    ]
  })
}

output "github_role_arns" {
  description = "Environment-specific role ARNs for GitHub Actions"
  value       = { for key, role in aws_iam_role.github : key => role.arn }
}
