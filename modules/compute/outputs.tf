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

output "task_definition_arn" {
  description = "Expected task definition revision even if ECS falls back to an older revision"
  value       = one(aws_ecs_task_definition.app[*].arn)
}
