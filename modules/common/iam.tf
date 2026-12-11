data "aws_partition" "current" {}

resource "aws_iam_role" "app_ssm" {
  name        = "${var.name}-app-ssm"
  description = "Allows app EC2 instances to register with AWS Systems Manager"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "app_ssm" {
  role       = aws_iam_role.app_ssm.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "app_ssm" {
  name = "${var.name}-app-ssm"
  role = aws_iam_role.app_ssm.name
  tags = var.tags
}
