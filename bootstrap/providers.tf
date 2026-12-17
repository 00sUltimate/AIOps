provider "aws" {
  region              = var.region
  allowed_account_ids = var.github_actions == null ? null : [var.github_actions.account_id]

  default_tags {
    tags = var.tags
  }
}
