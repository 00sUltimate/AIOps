output "security_group_ids" {
  description = "Security group IDs keyed by workload (alb, app, pgbouncer, postgres)"
  value       = { for workload, group in aws_security_group.this : workload => group.id }

  depends_on = [
    aws_vpc_security_group_ingress_rule.alb_public,
    aws_vpc_security_group_ingress_rule.internal,
    aws_vpc_security_group_egress_rule.internal,
    aws_vpc_security_group_egress_rule.app_web,
  ]
}
