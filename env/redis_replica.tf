# 준비 확인은 컨테이너가 떠 있는지만 본다. 동기화를 기다리면 확인이 시간 초과될 때 수집기가 설치되지 않는다.
# 앱은 Redis 주소를 하나만 받으므로 Nginx와 WAS에는 이 노드의 주소를 넘기지 않는다.
module "redis_replica" {
  count  = contains(var.data_replicas, "redis") ? 1 : 0
  source = "../modules/container_host"

  name              = "redis-replica"
  tags              = var.tags
  region            = var.region
  subnet_id         = module.network.storage_placement.data_subnet_id
  security_group_id = module.common.security_group_ids.redis
  # 다시 동기화하는 동안 데이터의 약 2배 메모리를 쓸 수 있어 primary(t3.micro)보다 크게 둔다.
  instance_type = "t3.small"
  image         = { repository = "tripadvisor/redis", digest = var.redis_image_digest }
  standby       = { metrics_role = "redis" }
  environment   = { REDIS_PRIMARY_HOST = module.redis[0].private_ip }
  secret_name   = var.data_secret_name
  secret_env    = { REDIS_PASSWORD = "REDIS_PASSWORD" }
  ready_command = "docker exec redis-replica true"
  exporters     = local.host_exporters["redis"]
}
