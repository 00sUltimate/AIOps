# 준비 확인은 컨테이너가 떠 있는지만 본다. 복제본을 다 받을 때까지 기다리면 확인이 먼저 시간 초과되어 수집기가 설치되지 않는다.
module "postgres_replica" {
  count  = contains(var.data_replicas, "postgres") ? 1 : 0
  source = "../modules/container_host"

  name              = "postgres-replica"
  tags              = var.tags
  region            = var.region
  subnet_id         = module.network.storage_placement.data_subnet_id
  security_group_id = module.common.security_group_ids.postgres
  instance_type     = "t3.micro"
  image             = { repository = "tripadvisor/postgres", digest = var.storage_images.postgres }
  # 복제본 데이터는 루트 디스크에 쌓인다.
  standby = { metrics_role = "postgres", root_volume_size_gib = var.postgres_data_volume_size_gib + 10 }
  environment = {
    PG_ROLE      = "replica"
    PRIMARY_HOST = module.storage.postgres_endpoint.host
    # modules/storage/credentials.py가 만드는 계정과 같아야 한다.
    REPLICATION_USER = "replicator"
  }
  secret_name = var.data_secret_name
  secret_env = {
    REPLICATION_PASSWORD = "PG_REPLICATION_PASSWORD"
    MONITOR_DB_PASSWORD  = "PG_MONITOR_PASSWORD"
  }
  ready_command = "docker exec postgres-replica true"
  exporters = merge({
    for name in ["node", "postgres"] :
    name => merge(local.host_exporter_catalog[name], { image = "${local.host_exporter_catalog[name].image}@${var.storage_exporter_images[name]}" })
    if lookup(var.storage_exporter_images, name, null) != null
  }, local.cadvisor)
}
