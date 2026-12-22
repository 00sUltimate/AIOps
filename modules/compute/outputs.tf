output "https_host" {
  description = "Public domain only when the HTTPS listener and DNS alias are enabled"
  value       = one(aws_route53_record.was[*].name)
  precondition {
    condition     = !var.was_https_enabled || local.reviewed_was
    error_message = "Enable HTTPS only for a reviewed TripAdvisor release."
  }
}

output "repository_url" {
  description = "Push application images to this ECR repository"
  value       = local.repository_url
}

output "alb_dns_name" {
  description = "Public WAS load balancer DNS name once the runtime is enabled"
  value       = one(aws_lb.app[*].dns_name)
}

output "cluster_name" {
  description = "ECS cluster name once the runtime is enabled"
  value       = one(aws_ecs_cluster.app[*].name)
}

output "scale_out_asg_name" {
  description = "Second-AZ worker group, initially at zero capacity"
  value       = local.deploy_app ? aws_autoscaling_group.ecs["scale-out"].name : null
}

output "service_name" {
  description = "ECS service to verify after a WAS deployment"
  value       = one(aws_ecs_service.app[*].name)
}

# 리소스 속성을 읽으면 모니터링 호스트의 생성이 ECS 서비스의 안정화를 기다린다. 이름은 ecs.tf 와 같아야 한다.
output "was_service" {
  description = "ECS cluster and service names built from the inputs alone, null while the runtime is disabled"
  value       = local.deploy_app ? { cluster = "${var.name}-was", service = "${var.name}-was" } : null
}

output "task_definition_arn" {
  description = "Expected task definition revision even if ECS falls back to an older revision"
  value       = one(aws_ecs_task_definition.app[*].arn)
}

output "was_environment" {
  description = "Plain environment variables of the WAS container once the runtime is enabled"
  value       = local.deploy_app ? { for entry in jsondecode(aws_ecs_task_definition.app[0].container_definitions)[0].environment : entry.name => entry.value } : null
}

output "target_group_arn" {
  description = "ALB target group of the WAS, available before the ECS service is stable. Null while the runtime is disabled."
  value       = one(aws_lb_target_group.app[*].arn)
}
