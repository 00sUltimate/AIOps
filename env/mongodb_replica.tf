# 투표권 없는 멤버로 스스로 합류한다. 준비 확인은 컨테이너가 떠 있는지만 본다. 초기 동기화를 기다리면 확인이 시간 초과될 때 수집기가 설치되지 않는다.
# 관리자 계정은 복제로 따라오며, 초기화 변수를 넘기면 이미지가 기동을 거부한다.
module "mongodb_replica" {
  count  = contains(var.data_replicas, "mongodb") ? 1 : 0
  source = "../modules/container_host"

  name              = "mongodb-replica"
  tags              = var.tags
  region            = var.region
  subnet_id         = module.network.storage_placement.data_subnet_id
  security_group_id = module.common.security_group_ids.mongodb
  instance_type     = "t3.small"
  image             = { repository = "tripadvisor/mongodb", digest = var.mongodb_image_digest }
  # 멤버 데이터는 루트 디스크에 쌓인다.
  standby = { metrics_role = "mongodb", root_volume_size_gib = var.mongodb_data_volume_size_gib + 10 }
  environment = {
    MONGO_REPLSET      = "rs0"
    MONGO_PRIMARY_ADDR = "${module.mongodb[0].private_ip}:27017"
    # 멤버 목록에 들어가는 자기 주소다. 인터페이스가 노드보다 먼저 생기므로 자기 모듈의 출력을 쓸 수 있다.
    MONGO_MEMBER_ADDR = "${module.mongodb_replica[0].stable_ip}:27017"
  }
  secret_name  = var.data_secret_name
  secret_env   = { for key in ["MONGO_MONITOR_USER", "MONGO_MONITOR_PASSWORD"] : key => key }
  secret_files = { "/run/secrets/mongo-keyfile" = "MONGO_KEYFILE" }
  # 멤버 목록에서 빠지기(최대 10초)와 mongod 종료(기본 15초)가 이어진다. 이미지 README가 40초를 요구한다.
  stop_timeout  = 40
  ready_command = "docker exec mongodb-replica true"
  exporters     = local.host_exporters["mongodb"]
}
