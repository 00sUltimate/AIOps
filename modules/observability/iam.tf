data "aws_partition" "current" {
  count = var.enabled ? 1 : 0
}

resource "aws_iam_role" "monitoring" {
  count = var.enabled ? 1 : 0

  name        = "${var.name}-monitoring-ssm"
  description = "Allows the monitoring host to register with Systems Manager"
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

resource "aws_iam_role_policy_attachment" "monitoring_ssm" {
  count = var.enabled ? 1 : 0

  role       = aws_iam_role.monitoring[0].name
  policy_arn = "arn:${data.aws_partition.current[0].partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "monitoring" {
  count = var.enabled ? 1 : 0

  name = "${var.name}-monitoring-ssm"
  role = aws_iam_role.monitoring[0].name
  tags = var.tags
}
