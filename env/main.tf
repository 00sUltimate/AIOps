locals {
  # Nginx를 켜면 WAS는 데이터 계층에 Nginx 주소로만 접속한다. 포트는 같다.
  nginx_host = one(module.nginx[*].private_ip)

  # DockerSource의 exporters · node-exporter compose 조각과 같은 이미지 · 옵션을 쓴다. node 밖의 이름은 그 호스트에만 뜬다.
  host_exporter_catalog = {
    node = {
      image   = "prom/node-exporter"
      port    = 9100
      options = "--pid host --volume /:/host:ro,rslave"
      args    = "--path.rootfs=/host"
    }
    redis = {
      image   = "oliver006/redis_exporter"
      port    = 9121
      options = "--env REDIS_ADDR=redis://127.0.0.1:6379"
      # /scrape?target=는 요청이 지정한 주소로 Redis 비밀번호를 보낸다.
      args = "--disable-scrape-endpoint"
      env  = { REDIS_PASSWORD = "REDIS_PASSWORD" }
    }
    nginx = {
      image = "nginx/nginx-prometheus-exporter"
      port  = 9113
      args  = "--nginx.scrape-uri=http://127.0.0.1:8081/nginx_status"
    }
    mongodb = {
      image   = "percona/mongodb_exporter"
      port    = 9216
      options = "--env MONGODB_URI=mongodb://127.0.0.1:27017/admin?directConnection=true"
      args    = "--collector.diagnosticdata --collector.replicasetstatus"
      env     = { MONGODB_USER = "MONGO_MONITOR_USER", MONGODB_PASSWORD = "MONGO_MONITOR_PASSWORD" }
    }
    # 복제본 대기 노드용이다. primary의 수집기는 modules/storage가 같은 값으로 띄운다.
    postgres = {
      image   = "quay.io/prometheuscommunity/postgres-exporter"
      port    = 9187
      options = "--env DATA_SOURCE_URI=127.0.0.1:5432/postgres?sslmode=disable --env DATA_SOURCE_USER=pgmonitor"
      env     = { DATA_SOURCE_PASS = "MONITOR_DB_PASSWORD" }
    }
  }
  # 모든 Docker 호스트가 같은 정의를 쓴다. 다이제스트가 없으면 빈 map이다.
  cadvisor = {
    for digest in var.cadvisor_image_digest[*] : "cadvisor" => {
      image   = "gcr.io/cadvisor/cadvisor@${digest}"
      port    = 9101
      options = "--volume /:/rootfs:ro --volume /var/run:/var/run:ro --volume /sys:/sys:ro --volume /var/lib/docker:/var/lib/docker:ro"
      args    = "--port=9101 --docker_only=true --store_container_labels=false --enable_metrics=cpu,memory"
    }
  }
  # 키가 jihodoo.shop 의 하위 도메인이다. 코어는 부팅 실패가 ALB 를 막지 않게 준비를 기다리지 않는 주소를 쓴다.
  public_consoles = {
    for name, console in {
      grafana    = { ip = module.observability.private_ip, port = 3000, health_path = "/api/health", priority = 100, methods = [] }
      prometheus = { ip = module.observability.private_ip, port = 9090, health_path = "/-/healthy", priority = 110, methods = [] }
      core       = { ip = one(module.core[*].stable_ip), port = 8080, health_path = "/actuator/health", priority = 120, methods = ["GET"] }
    } : name => console if var.public_consoles_enabled
  }
  host_exporters = {
    for host in ["redis", "nginx", "mongodb"] : host => merge({
      for name, exporter in local.host_exporter_catalog :
      name => merge(exporter, { image = "${exporter.image}@${var.host_exporter_images[name]}" })
      if contains(["node", host], name) && lookup(var.host_exporter_images, name, null) != null
    }, local.cadvisor)
  }
}

module "network" {
  source = "../modules/network"

  name                  = var.name
  tags                  = var.tags
  vpc_cidr              = var.network_vpc_cidr
  availability_zone_ids = var.network_availability_zone_ids
}

module "compute" {
  source = "../modules/compute"

  name                         = var.name
  tags                         = var.tags
  vpc_id                       = module.network.vpc_id
  public_subnet_ids            = values(module.network.public_subnet_ids)
  primary_app_subnet_id        = module.network.app_placement.primary_subnet_id
  scale_out_app_subnet_id      = module.network.app_placement.scale_out_subnet_id
  alb_security_group_id        = module.common.security_group_ids.alb
  app_security_group_id        = module.common.security_group_ids.app
  app_instance_profile_name    = module.common.app_instance_profile_name
  app_instance_role_name       = module.common.app_instance_role_name
  app_port                     = var.app_port
  app_image_tag                = var.was_release == null ? var.app_image_tag : var.was_release.tag
  expected_image_digest        = try(var.was_release.digest, null)
  was_secret_name              = var.was_secret_name
  was_db_url                   = module.storage.pgbouncer_endpoint == null ? null : "jdbc:postgresql://${coalesce(local.nginx_host, module.storage.pgbouncer_endpoint.host)}:${module.storage.pgbouncer_endpoint.port}/${var.was_db_name}"
  was_db_direct_url            = module.storage.postgres_endpoint == null ? null : "jdbc:postgresql://${coalesce(local.nginx_host, module.storage.postgres_endpoint.host)}:${module.storage.postgres_endpoint.port}/${var.was_db_name}"
  was_db_read_url              = contains(var.data_replicas, "postgres") ? "jdbc:postgresql://${local.nginx_host}:5433/${var.was_db_name}" : null
  was_redis_endpoint           = length(module.redis) == 0 ? null : { host = coalesce(local.nginx_host, module.redis[0].private_ip), port = 6379 }
  was_log_forwarder            = var.fluentd_image_digest == null ? null : { image_digest = var.fluentd_image_digest, mongo_host = local.nginx_host, mongo_db = "aiops" }
  was_https_enabled            = coalesce(var.was_https_enabled, var.was_release != null)
  existing_ecr_repository_name = var.existing_ecr_repository_name
  app_health_path              = var.app_health_path
  cadvisor                     = local.cadvisor
  # 조건은 module.common의 monitoring_enabled와 같다.
  monitoring_security_group_ids = var.observability_images == null ? [] : [module.common.security_group_ids.monitoring]
  consoles                      = local.public_consoles
}

module "web" {
  count  = var.web_bucket_name == null ? 0 : 1
  source = "../modules/web"
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  name               = var.name
  tags               = var.tags
  bucket_name        = var.web_bucket_name
  domain             = var.web_domain
  certificate_domain = var.web_certificate_domain
  zone_name          = var.web_zone_name
  api_origin_domain  = var.web_api_origin_domain
}

module "storage" {
  source = "../modules/storage"

  name                          = var.name
  tags                          = var.tags
  images                        = var.storage_images
  region                        = var.region
  was_secret_name               = var.was_secret_name
  data_secret_name              = var.data_secret_name
  exporter_images               = var.storage_exporter_images
  cadvisor                      = local.cadvisor
  db_name                       = var.was_db_name
  boot_generation               = var.storage_boot_generation
  data_subnet_id                = module.network.storage_placement.data_subnet_id
  data_subnet_availability_zone = module.network.storage_placement.data_subnet_availability_zone
  postgres_security_group_id    = module.common.security_group_ids.postgres
  pgbouncer_security_group_id   = module.common.security_group_ids.pgbouncer
  postgres_data_volume_size_gib = var.postgres_data_volume_size_gib
}

# 준비 확인은 인증을 거친 PING 이어야 비밀번호가 반영된 서버로 본다.
module "redis" {
  count  = var.redis_image_digest == null ? 0 : 1
  source = "../modules/container_host"

  name              = "redis"
  tags              = var.tags
  region            = var.region
  subnet_id         = module.network.storage_placement.data_subnet_id
  security_group_id = module.common.security_group_ids.redis
  instance_type     = "t3.micro"
  image             = { repository = "tripadvisor/redis", digest = var.redis_image_digest }
  secret_name       = var.data_secret_name
  secret_env        = { REDIS_PASSWORD = "REDIS_PASSWORD" }
  ready_command     = "docker exec redis sh -c 'REDISCLI_AUTH=\"$REDIS_PASSWORD\" redis-cli ping' | grep -qx PONG"
  boot_generation   = var.redis_boot_generation
  exporters         = local.host_exporters["redis"]
}

# 준비 확인은 수신 여부만 본다. 업스트림까지 확인하면 DB가 잠깐 내려간 동안 Nginx 부팅이 실패한다.
module "nginx" {
  count  = var.nginx_image_digest == null ? 0 : 1
  source = "../modules/container_host"

  name              = "nginx"
  tags              = var.tags
  region            = var.region
  subnet_id         = module.network.storage_placement.data_subnet_id
  security_group_id = module.common.security_group_ids.nginx
  instance_type     = "t3.micro"
  image             = { repository = "tripadvisor/nginx", digest = var.nginx_image_digest }
  environment = merge(
    {
      PGBOUNCER_UPSTREAM = "${module.storage.pgbouncer_endpoint.host}:${module.storage.pgbouncer_endpoint.port}"
      POSTGRES_UPSTREAM  = "${module.storage.postgres_endpoint.host}:${module.storage.postgres_endpoint.port}"
      REDIS_UPSTREAM     = "${module.redis[0].private_ip}:6379"
    },
    { for replica in module.postgres_replica : "POSTGRES_REPLICA_UPSTREAM" => "${replica.stable_ip}:5432" },
    # 준비를 기다리지 않는 주소를 써서 MongoDB의 부팅 실패가 WAS의 DB · Redis 경로를 막지 않게 한다.
    var.was_log_store_enabled ? { MONGODB_UPSTREAM = "${module.mongodb[0].stable_ip}:27017" } : {},
  )
  ready_command   = "for port in 6432 5432 6379${contains(var.data_replicas, "postgres") ? " 5433" : ""}${var.was_log_store_enabled ? " 27017" : ""}; do (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null || return 1; done"
  boot_generation = var.nginx_boot_generation
  exporters       = local.host_exporters["nginx"]
}

# rs-init.sh는 여러 번 돌려도 되고 쓰기 가능한 PRIMARY와 계정까지 확인해야 성공하므로 초기화와 준비 확인을 겸한다.
# 멤버 주소는 다른 호스트가 닿아야 하므로 localhost가 아니라 사설 IP로 등록한다. IP가 바뀌면 기존 볼륨은 PRIMARY가 되지 못하므로 고정한다.
module "mongodb" {
  count  = var.mongodb_image_digest == null ? 0 : 1
  source = "../modules/container_host"

  name              = "mongodb"
  tags              = var.tags
  region            = var.region
  subnet_id         = module.network.storage_placement.data_subnet_id
  security_group_id = module.common.security_group_ids.mongodb
  stable_address    = true
  instance_type     = "t3.small"
  image             = { repository = "tripadvisor/mongodb", digest = var.mongodb_image_digest }
  environment = merge(
    { MONGO_REPLSET = "rs0", MONGO_CORE_DB = "aiops" },
    var.was_log_store_enabled ? { MONGO_LOG_CAPPED_BYTES = tostring(var.was_log_store_capped_bytes) } : {},
  )
  secret_name = var.data_secret_name
  # 없는 키가 있으면 부팅이 실패하므로 로그 계정은 켰을 때만 요구한다.
  secret_env = {
    for key in concat(
      [
        "MONGO_INITDB_ROOT_USERNAME", "MONGO_INITDB_ROOT_PASSWORD",
        "MONGO_MONITOR_USER", "MONGO_MONITOR_PASSWORD",
        "MONGO_CORE_USER", "MONGO_CORE_PASSWORD",
      ],
      var.was_log_store_enabled ? ["MONGO_LOG_USER", "MONGO_LOG_PASSWORD"] : [],
    ) : key => key
  }
  secret_files = { "/run/secrets/mongo-keyfile" = "MONGO_KEYFILE" }
  data_volume = {
    size_gib          = var.mongodb_data_volume_size_gib
    availability_zone = module.network.storage_placement.data_subnet_availability_zone
    container_path    = "/data/db"
  }
  # 멤버 목록에 닿지 않는 2번째 멤버가 있으면 종료에 약 18초가 걸린다. 이미지 README가 40초를 요구한다.
  stop_timeout = 40
  ready_command = join(" && ", concat(
    # 로그 적재를 모르는 옛 이미지는 설정을 무시하고 정상으로 뜨므로 여기서 실패시킨다.
    var.was_log_store_enabled ? ["docker exec mongodb grep -q MONGO_LOG_CAPPED_BYTES /usr/local/bin/rs-init.sh"] : [],
    [
      "token=$(curl -fsS -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)",
      "ip=$(curl -fsS -H \"X-aws-ec2-metadata-token: $token\" http://169.254.169.254/latest/meta-data/local-ipv4)",
      "docker exec -e \"MONGO_RS_MEMBERS=$ip:27017\" mongodb rs-init.sh",
    ],
  ))
  boot_generation = var.mongodb_boot_generation
  exporters       = local.host_exporters["mongodb"]
}

module "observability" {
  source = "../modules/observability"

  name                        = var.name
  tags                        = var.tags
  region                      = var.region
  images                      = var.observability_images
  app_subnet_id               = module.network.app_placement.primary_subnet_id
  security_group_id           = lookup(module.common.security_group_ids, "monitoring", null)
  vpc_id                      = module.network.vpc_id
  was_service                 = module.compute.was_service
  alertmanager_webhook_url    = local.alertmanager_webhook.url
  alertmanager_webhook_secret = local.alertmanager_webhook.secret
  cadvisor                    = local.cadvisor
  grafana_root_url            = var.public_consoles_enabled ? "https://grafana.jihodoo.shop/" : null
}

moved {
  from = module.observability.aws_security_group.monitoring[0]
  to   = module.common.aws_security_group.this["monitoring"]
}

moved {
  from = module.observability.aws_vpc_security_group_egress_rule.monitoring_web["80"]
  to   = module.common.aws_vpc_security_group_egress_rule.data_web["monitoring-80"]
}

moved {
  from = module.observability.aws_vpc_security_group_egress_rule.monitoring_web["443"]
  to   = module.common.aws_vpc_security_group_egress_rule.data_web["monitoring-443"]
}

module "common" {
  source = "../modules/common"

  name                  = var.name
  tags                  = var.tags
  vpc_id                = module.network.vpc_id
  app_port              = var.app_port
  redis_enabled         = var.redis_image_digest != null
  nginx_enabled         = var.nginx_image_digest != null
  mongodb_enabled       = var.mongodb_image_digest != null
  monitoring_enabled    = var.observability_images != null
  core_enabled          = var.core_image_digest != null
  nginx_exclusive       = var.nginx_exclusive
  data_replicas         = var.data_replicas
  was_log_store_enabled = var.was_log_store_enabled

  public_consoles_enabled = var.public_consoles_enabled
}
