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
    condition     = length(aws_iam_role.github) == 0 && length(aws_iam_openid_connect_provider.github) == 0 && length(data.aws_iam_openid_connect_provider.github) == 0 && length(aws_s3_bucket.loadtest) == 0 && length(aws_iam_role.loadtest_publish) == 0
    error_message = "GitHub integration must be opt-in."
  }
}

run "loadtest_only" {
  command = plan
  variables {
    loadtest_bucket_name = "aiops-test-k6"
  }
  assert {
    condition = (
      length(aws_iam_role.github) == 0 &&
      aws_s3_bucket_public_access_block.loadtest[0].block_public_policy &&
      aws_s3_bucket_public_access_block.loadtest[0].restrict_public_buckets &&
      one(aws_s3_bucket_versioning.loadtest[0].versioning_configuration).status == "Enabled" &&
      one(jsondecode(aws_iam_role.loadtest_publish[0].assume_role_policy).Statement).Condition.StringEquals["token.actions.githubusercontent.com:sub"] == "repo:00sUltimate@366810753/AIOps-LoadTest@1507913001:ref:refs/heads/main" &&
      one(jsondecode(aws_iam_role_policy.loadtest_publish[0].policy).Statement).Action == "s3:PutObject" &&
      one(jsondecode(aws_iam_role_policy.loadtest_publish[0].policy).Statement).Resource == "arn:aws:s3:::aiops-test-k6/k6/current.tar.gz"
    )
    error_message = "Only the LoadTest main branch should publish the bundle without enabling Terraform roles."
  }
}

run "standalone_provider" {
  command = plan
  variables {
    loadtest_bucket_name     = "aiops-test-k6"
    loadtest_create_provider = true
  }
  assert {
    condition     = length(aws_iam_openid_connect_provider.github) == 1 && length(data.aws_iam_openid_connect_provider.github) == 0
    error_message = "Create one provider only when requested."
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
