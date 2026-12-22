locals {
  # Nginx를 켜면 WAS는 데이터 계층에 Nginx 주소로만 접속한다. 포트는 같다.
  nginx_host = one(module.nginx[*].private_ip)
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
  primary_app_subnet_id        = module.network.primary.app_subnet_id
  scale_out_app_subnet_id      = module.network.scale_out.app_subnet_id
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
  was_redis_endpoint           = length(module.redis) == 0 ? null : { host = coalesce(local.nginx_host, module.redis[0].private_ip), port = 6379 }
  was_https_enabled            = coalesce(var.was_https_enabled, var.was_release != null)
  existing_ecr_repository_name = var.existing_ecr_repository_name
  app_health_path              = var.app_health_path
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
  environment = {
    PGBOUNCER_UPSTREAM = "${module.storage.pgbouncer_endpoint.host}:${module.storage.pgbouncer_endpoint.port}"
    POSTGRES_UPSTREAM  = "${module.storage.postgres_endpoint.host}:${module.storage.postgres_endpoint.port}"
    REDIS_UPSTREAM     = "${module.redis[0].private_ip}:6379"
  }
  ready_command   = "for port in 6432 5432 6379; do (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null || return 1; done"
  boot_generation = var.nginx_boot_generation
}

module "observability" {
  source = "../modules/observability"

  name            = var.name
  tags            = var.tags
  enabled         = var.observability_enabled
  vpc_id          = module.network.vpc_id
  app_subnet_id   = module.network.primary.app_subnet_id
  alb_dns_name    = module.compute.alb_dns_name
  app_health_path = var.app_health_path
}

module "common" {
  source = "../modules/common"

  name            = var.name
  tags            = var.tags
  vpc_id          = module.network.vpc_id
  app_port        = var.app_port
  redis_enabled   = var.redis_image_digest != null
  nginx_enabled   = var.nginx_image_digest != null
  nginx_exclusive = var.nginx_exclusive
}
