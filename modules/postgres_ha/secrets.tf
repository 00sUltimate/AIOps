# Fetch credentials on each boot, never via Terraform data sources or launch-template secrets.
resource "aws_iam_role" "postgres" {
  name_prefix = "${local.scope}-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_instance_profile" "postgres" {
  name_prefix = "${local.scope}-"
  role        = aws_iam_role.postgres.name
}

resource "aws_iam_role_policy" "secret" {
  name = "postgres-bootstrap"
  role = aws_iam_role.postgres.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = var.config.secret_arn
    }]
  })
}

# Isolated data subnets have no Internet route. Do not override VPC-wide DNS.
resource "aws_vpc_endpoint" "secrets" {
  vpc_id              = var.vpc_id
  service_name        = "com.amazonaws.${var.region}.secretsmanager"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = false
  subnet_ids          = var.data_subnet_ids
  security_group_ids  = [aws_security_group.ha["secrets"].id]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [for grant in [
      { principal = aws_iam_role.postgres.arn, secret = var.config.secret_arn },
      { principal = aws_iam_role.proxy.arn, secret = var.config.proxy_secret_arn }
      ] : {
      Effect    = "Allow"
      Principal = { AWS = grant.principal }
      Action    = "secretsmanager:GetSecretValue"
      Resource  = grant.secret
    }]
  })
  lifecycle {
    precondition {
      condition = alltrue([for arn in [var.config.secret_arn, var.config.proxy_secret_arn] :
        startswith(arn, "arn:aws:secretsmanager:${var.region}:")
      ])
      error_message = "Use secrets in the PostgreSQL cluster region."
    }
  }
}
