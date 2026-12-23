locals {
  # 준비를 기다리지 않는 주소를 써서 코어의 부팅 실패가 모니터링 호스트를 막지 않게 한다.
  alertmanager_webhook = {
    url    = var.core_image_digest == null ? var.alertmanager_webhook_url : "http://${module.core[0].stable_ip}:8080/internal/v1/alerts"
    secret = var.core_image_digest == null ? var.alertmanager_webhook_secret : { name = var.core_secret_name, key = "AIOPS_WEBHOOK_TOKEN" }
  }
  # 코어가 대수를 조정할 수 있는 복제본 대기 노드 그룹이다. 계층 이름은 코어의 환경 변수 이름에 들어간다.
  data_replica_asg_names = {
    for tier, name in {
      mongodb  = one(module.mongodb_replica[*].asg_name)
      postgres = one(module.postgres_replica[*].asg_name)
      redis    = one(module.redis_replica[*].asg_name)
    } : tier => name if name != null
  }
}

# 코어는 MongoDB가 없으면 종료하므로 준비된 뒤에 나오는 private_ip를 쓴다.
module "core" {
  count  = var.core_image_digest == null ? 0 : 1
  source = "../modules/container_host"

  name              = "core"
  tags              = var.tags
  region            = var.region
  subnet_id         = module.network.app_placement.primary_subnet_id
  security_group_id = module.common.security_group_ids.core
  stable_address    = true
  instance_type     = "t3.small"
  image             = { repository = "tripadvisor/infcore", digest = var.core_image_digest }
  environment = merge(
    {
      AIOPS_MODE           = var.core_mode
      AWS_REGION           = var.region
      AIOPS_PROMETHEUS_URL = "http://${module.observability.private_ip}:9090"
      # 계정은 user data에 남지 않는다. Spring이 기동할 때 secret에서 온 환경 변수로 푼다.
      AIOPS_MONGODB_URI = "mongodb://$${MONGO_CORE_USER}:$${MONGO_CORE_PASSWORD}@${module.mongodb[0].private_ip}:27017/aiops"
    },
    module.compute.was_service == null ? {} : {
      AIOPS_ECS_CLUSTER      = module.compute.was_service.cluster
      AIOPS_ECS_SERVICE      = module.compute.was_service.service
      AIOPS_ECS_MAX_COUNT    = tostring(module.compute.was_max_count)
      AIOPS_TARGET_GROUP_ARN = module.compute.target_group_arn
    },
    length(local.data_replica_asg_names) == 0 ? {} : { AIOPS_ASG_NAMES = join(",", values(local.data_replica_asg_names)) },
    { for tier, name in local.data_replica_asg_names : "AIOPS_${upper(tier)}_ASG_NAME" => name },
    var.core_llm == null ? {} : {
      AIOPS_LLM_BASE_URL = var.core_llm.base_url
      AIOPS_LLM_MODEL    = var.core_llm.model
    },
  )
  secret_name = var.core_secret_name
  # 없는 키가 있으면 부팅이 실패하므로 LLM 키는 켰을 때만 요구한다.
  secret_env = {
    for key in concat(
      ["AIOPS_CONSOLE_PASSWORD", "AIOPS_WEBHOOK_TOKEN", "MONGO_CORE_USER", "MONGO_CORE_PASSWORD"],
      var.core_llm == null ? [] : ["AIOPS_LLM_API_KEY"],
    ) : key => key
  }
  ready_command   = "curl -fsS -o /dev/null --max-time 10 http://127.0.0.1:8080/actuator/health"
  boot_generation = var.core_boot_generation
  exporters       = local.cadvisor
}

data "aws_partition" "current" {
  count = var.core_image_digest == null ? 0 : 1
}

# 조치는 WAS 서비스 하나와 복제본 대기 노드 그룹의 대수로 한정한다. 재부팅 권한은 주지 않는다.
resource "aws_iam_role_policy" "core_actions" {
  count = var.core_image_digest == null ? 0 : 1

  name = "core-actions"
  role = module.core[0].role_name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      # DescribeTargetHealth 는 리소스 수준 제한을 지원하지 않는다.
      [{ Effect = "Allow", Action = "elasticloadbalancing:DescribeTargetHealth", Resource = "*" }],
      flatten([for was in module.compute.was_service[*] : [
        # 코어가 UpdateService 를 직접 부르지는 않지만, AWS 문서가 ECS 대상을 등록하는 쪽에 두 권한을 모두 요구한다.
        {
          Effect   = "Allow"
          Action   = ["ecs:DescribeServices", "ecs:UpdateService"]
          Resource = "arn:${data.aws_partition.current[0].partition}:ecs:${var.region}:${var.aws_account_id}:service/${was.cluster}/${was.service}"
        },
        {
          Effect   = "Allow"
          Action   = "ecs:StopTask"
          Resource = "arn:${data.aws_partition.current[0].partition}:ecs:${var.region}:${var.aws_account_id}:task/${was.cluster}/*"
        },
        {
          Effect   = "Allow"
          Action   = "ecs:ListTasks"
          Resource = "*"
          Condition = {
            ArnEquals = {
              "ecs:cluster" = "arn:${data.aws_partition.current[0].partition}:ecs:${var.region}:${var.aws_account_id}:cluster/${was.cluster}"
            }
          }
        },
      ]]),
      flatten([for names in [values(local.data_replica_asg_names)] : [
        # DescribeAutoScalingGroups 는 리소스 수준 제한을 지원하지 않는다.
        { Effect = "Allow", Action = "autoscaling:DescribeAutoScalingGroups", Resource = "*" },
        {
          Effect = "Allow"
          Action = "autoscaling:SetDesiredCapacity"
          Resource = [
            for name in names :
            "arn:${data.aws_partition.current[0].partition}:autoscaling:${var.region}:${var.aws_account_id}:autoScalingGroup:*:autoScalingGroupName/${name}"
          ]
        },
      ] if length(names) > 0]),
    )
  })
}

# 대상의 ARN은 WAS 서비스가 안정된 뒤에 정해진다. core_actions 에 합치면 나머지 조치 권한까지 그때를 기다리고 첫 계획에서 내용이 보이지 않는다.
resource "aws_iam_role_policy" "core_scaling" {
  count = var.core_image_digest == null ? 0 : length(module.compute.was_service[*])

  name = "core-scaling"
  role = module.core[0].role_name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # DescribeScalableTargets 는 리소스 수준 제한을 지원하지 않는다.
      { Effect = "Allow", Action = "application-autoscaling:DescribeScalableTargets", Resource = "*" },
      { Effect = "Allow", Action = "application-autoscaling:RegisterScalableTarget", Resource = module.compute.was_scalable_target_arn },
    ]
  })
}
