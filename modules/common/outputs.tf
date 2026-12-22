output "security_group_ids" {
  description = "Security group IDs keyed by workload (alb, app, pgbouncer, postgres, and redis, nginx, mongodb, monitoring and core when enabled)"
  value       = { for workload, group in aws_security_group.this : workload => group.id }

  depends_on = [
    aws_vpc_security_group_ingress_rule.alb_public,
    aws_vpc_security_group_ingress_rule.internal,
    aws_vpc_security_group_egress_rule.internal,
    aws_vpc_security_group_egress_rule.app_web,
    aws_vpc_security_group_egress_rule.data_web,
  ]
}

output "app_instance_profile_name" {
  description = "EC2 instance profile for accessing the app hosts through Systems Manager"
  value       = aws_iam_instance_profile.app_ssm.name

  depends_on = [aws_iam_role_policy_attachment.app_ssm]
}

output "app_instance_role_name" {
  description = "IAM role used by the app EC2 instance profile"
  value       = aws_iam_role.app_ssm.name
}

output "internal_connections" {
  description = "Names of the allowed connections between workloads"
  value       = keys(aws_vpc_security_group_ingress_rule.internal)
}
