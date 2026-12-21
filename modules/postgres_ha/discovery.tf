# Only proxy instances can query private DB addresses from the isolated subnets.
resource "aws_iam_role" "proxy" {
  name_prefix = "${var.name}-pg-proxy-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_instance_profile" "proxy" {
  name_prefix = "${var.name}-pg-proxy-"
  role        = aws_iam_role.proxy.name
}

resource "aws_iam_role_policy" "proxy" {
  name = "postgres-proxy"
  role = aws_iam_role.proxy.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = var.config.proxy_secret_arn
      }, {
      Effect    = "Allow"
      Action    = "ec2:DescribeInstances"
      Resource  = "*"
      Condition = { StringEquals = { "aws:SourceVpce" = aws_vpc_endpoint.discovery.id } }
    }]
  })
}

resource "aws_vpc_endpoint" "discovery" {
  vpc_id              = var.vpc_id
  service_name        = "com.amazonaws.${var.region}.ec2"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = false
  subnet_ids          = var.data_subnet_ids
  security_group_ids  = [aws_security_group.ha["discovery"].id]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = aws_iam_role.proxy.arn }
      Action    = "ec2:DescribeInstances"
      Resource  = "*"
    }]
  })
}
