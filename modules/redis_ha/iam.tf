resource "aws_iam_role" "redis" {
  name_prefix = "${local.group}-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_instance_profile" "redis" {
  name_prefix = "${local.group}-"
  role        = aws_iam_role.redis.name
}

resource "aws_iam_role_policy" "redis" {
  role = aws_iam_role.redis.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow", Action = "secretsmanager:GetSecretValue", Resource = var.config.secret_arn
        Condition = { StringEquals = { "aws:SourceVpce" = aws_vpc_endpoint.api["secretsmanager"].id } }
      },
      {
        Effect    = "Allow", Action = "dynamodb:PutItem", Resource = aws_dynamodb_table.bootstrap.arn
        Condition = { StringEquals = { "aws:SourceVpce" = aws_vpc_endpoint.dynamodb.id } }
      },
      {
        Effect    = "Allow", Action = "ec2:DescribeNetworkInterfaces", Resource = "*"
        Condition = { StringEquals = { "aws:SourceVpce" = aws_vpc_endpoint.api["ec2"].id } }
      },
      {
        Effect    = "Allow", Action = "ec2:AttachNetworkInterface", Resource = aws_network_interface.slot[*].arn
        Condition = { StringEquals = { "aws:SourceVpce" = aws_vpc_endpoint.api["ec2"].id } }
      },
      {
        Effect = "Allow", Action = "ec2:AttachNetworkInterface", Resource = "arn:aws:ec2:${var.region}:*:instance/*"
        Condition = { StringEquals = {
          "aws:SourceVpce"             = aws_vpc_endpoint.api["ec2"].id
          "ec2:ResourceTag/RedisGroup" = local.group
        } }
      }
    ]
  })
}
