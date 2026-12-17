mock_provider "aws" {
  mock_data "aws_iam_openid_connect_provider" {
    defaults = {
      arn            = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
      client_id_list = ["sts.amazonaws.com"]
    }
  }
}

variables {
  state_bucket_name = "aiops-test-state"
}

run "disabled_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_role.github) == 0 && length(aws_iam_openid_connect_provider.github) == 0 && length(data.aws_iam_openid_connect_provider.github) == 0
    error_message = "GitHub integration must be opt-in."
  }
}

run "use_existing_provider" {
  command = plan

  variables {
    github_actions = {
      account_id       = "123456789012"
      plan_policy_arn  = "arn:aws:iam::123456789012:policy/aiops-read"
      apply_policy_arn = "arn:aws:iam::123456789012:policy/aiops-provision"
    }
  }

  assert {
    condition = (
      length(aws_iam_openid_connect_provider.github) == 0 &&
      length(aws_iam_role.github) == 2 &&
      alltrue([for key, role in aws_iam_role.github :
        jsondecode(role.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == "repo:00sUltimate@366810753/AIOps@1495640911:environment:aiops-${key}" &&
        jsondecode(role.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:aud"] == "sts.amazonaws.com"
      ])
    )
    error_message = "Trust only the selected repository, STS and each matching environment."
  }
}

run "create_provider_when_missing" {
  command = plan

  variables {
    github_actions = {
      account_id        = "123456789012"
      plan_policy_arn   = "arn:aws:iam::123456789012:policy/aiops-read"
      apply_policy_arn  = "arn:aws:iam::123456789012:policy/aiops-provision"
      create_provider   = true
      immutable_subject = false
    }
  }

  assert {
    condition     = length(aws_iam_openid_connect_provider.github) == 1 && length(data.aws_iam_openid_connect_provider.github) == 0 && local.repo_subject == "00sUltimate/AIOps"
    error_message = "Create one provider only when explicitly requested."
  }
}

run "reject_shared_policy" {
  command = plan

  variables {
    github_actions = {
      account_id       = "123456789012"
      plan_policy_arn  = "arn:aws:iam::123456789012:policy/aiops-provision"
      apply_policy_arn = "arn:aws:iam::123456789012:policy/aiops-provision"
    }
  }

  expect_failures = [var.github_actions]
}
