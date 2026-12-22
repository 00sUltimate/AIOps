mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

variables {
  aws_account_id                = "123456789012"
  network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
  app_image_tag                 = null
  was_release                   = null
  existing_ecr_repository_name  = null
  observability_enabled         = false
}

run "mongodb_disabled_by_default" {
  command = plan

  assert {
    condition = (
      length(module.mongodb) == 0 && output.mongodb == null &&
      toset(keys(output.common.security_group_ids)) == toset(["alb", "app", "pgbouncer", "postgres"])
    )
    error_message = "Without a MongoDB digest no MongoDB host, volume, gate or security group may be planned."
  }
}

run "mongodb_from_digest" {
  command = plan

  variables {
    mongodb_image_digest = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
  }

  # 호스트 · 볼륨 · 게이트의 내용은 container_host 테스트와 아래 배선 테스트가 확인한다.
  assert {
    condition = (
      length(module.mongodb) == 1 && output.mongodb.port == 27017 &&
      toset(keys(output.common.security_group_ids)) == toset(["alb", "app", "pgbouncer", "postgres", "mongodb"]) &&
      toset(module.common.internal_connections) == toset(["alb_to_app", "app_to_pgbouncer", "app_to_postgres", "pgbouncer_to_postgres"])
    )
    error_message = "A MongoDB digest must plan the host and its security group without opening any connection to it."
  }
}

run "mongodb_host_wiring" {
  command = plan

  variables {
    mongodb_image_digest         = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
    mongodb_data_volume_size_gib = 30
    mongodb_boot_generation      = 2
    data_secret_name             = "aiops/data-test"
  }

  override_module {
    target = module.common
    outputs = {
      security_group_ids = {
        alb       = "sg-00000000000000001"
        app       = "sg-00000000000000002"
        pgbouncer = "sg-00000000000000003"
        postgres  = "sg-00000000000000004"
        mongodb   = "sg-00000000000000005"
      }
      app_instance_profile_name = "aiops-app-ssm"
      app_instance_role_name    = "aiops-app-ssm"
    }
  }

  override_module {
    target = module.network
    outputs = {
      data_route_table_id = "rtb-0123456789abcdef0"
      vpc_id              = "vpc-0123456789abcdef0"
      vpc_cidr            = "10.42.0.0/16"
      public_subnet_ids   = { apne2-az1 = "subnet-00000000000000001", apne2-az2 = "subnet-00000000000000002" }
      app_subnet_ids      = { apne2-az1 = "subnet-00000000000000003", apne2-az2 = "subnet-00000000000000004" }
      data_subnet_ids     = { apne2-az1 = "subnet-00000000000000005", apne2-az2 = "subnet-00000000000000006" }
      primary             = { app_subnet_id = "subnet-00000000000000003", data_subnet_id = "subnet-00000000000000005" }
      scale_out           = { app_subnet_id = "subnet-00000000000000004" }
      app_placement       = { primary_subnet_id = "subnet-00000000000000003", scale_out_subnet_id = "subnet-00000000000000004" }
      storage_placement   = { data_subnet_id = "subnet-00000000000000005", data_subnet_availability_zone = "ap-northeast-2a" }
    }
  }

  assert {
    condition = (
      module.mongodb[0].wiring.image_repository == "tripadvisor/mongodb" &&
      module.mongodb[0].wiring.image_digest == var.mongodb_image_digest &&
      module.mongodb[0].wiring.instance_type == "t3.small" &&
      module.mongodb[0].wiring.subnet_id == "subnet-00000000000000005" &&
      module.mongodb[0].wiring.security_group_ids == toset(["sg-00000000000000005"]) &&
      module.mongodb[0].wiring.stable_address &&
      module.mongodb[0].wiring.boot_generation == 2 &&
      module.mongodb[0].wiring.stop_timeout == 40
    )
    error_message = "The MongoDB host must run its own image on a t3.small in the data subnet with its own security group, a stable address, boot generation and a 40 second stop timeout."
  }

  assert {
    condition = (
      module.mongodb[0].wiring.data_volume.size_gib == 30 &&
      module.mongodb[0].wiring.data_volume.availability_zone == "ap-northeast-2a" &&
      module.mongodb[0].wiring.data_volume.container_path == "/data/db"
    )
    error_message = "The MongoDB data directory must live on a volume of the requested size in the data subnet's zone."
  }

  assert {
    condition = (
      module.mongodb[0].wiring.environment == tomap({ MONGO_REPLSET = "rs0", MONGO_CORE_DB = "aiops" }) &&
      module.mongodb[0].wiring.secret_name == "aiops/data-test" &&
      module.mongodb[0].wiring.secret_env == tomap({
        MONGO_INITDB_ROOT_USERNAME = "MONGO_INITDB_ROOT_USERNAME"
        MONGO_INITDB_ROOT_PASSWORD = "MONGO_INITDB_ROOT_PASSWORD"
        MONGO_MONITOR_USER         = "MONGO_MONITOR_USER"
        MONGO_MONITOR_PASSWORD     = "MONGO_MONITOR_PASSWORD"
        MONGO_CORE_USER            = "MONGO_CORE_USER"
        MONGO_CORE_PASSWORD        = "MONGO_CORE_PASSWORD"
      }) &&
      module.mongodb[0].wiring.secret_files == tomap({ "/run/secrets/mongo-keyfile" = "MONGO_KEYFILE" })
    )
    error_message = "All accounts and the keyFile must come from the data secret, the keyFile only as a file, and only the replica set and core database names may be plain."
  }

  assert {
    condition = module.mongodb[0].wiring.ready_command == join(" && ", [
      "token=$(curl -fsS -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)",
      "ip=$(curl -fsS -H \"X-aws-ec2-metadata-token: $token\" http://169.254.169.254/latest/meta-data/local-ipv4)",
      "docker exec -e \"MONGO_RS_MEMBERS=$ip:27017\" mongodb rs-init.sh",
    ])
    error_message = "READY must wait for rs-init.sh to register the private address and find a writable primary."
  }
}

run "mongodb_output" {
  command = plan

  variables {
    mongodb_image_digest = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
  }

  override_module {
    target  = module.mongodb
    outputs = { private_ip = "10.42.32.50", data_volume_id = "vol-0123456789abcdef0" }
  }

  assert {
    condition     = output.mongodb == { host = "10.42.32.50", port = 27017, data_volume_id = "vol-0123456789abcdef0" }
    error_message = "The output must give the address and data volume of the MongoDB host."
  }
}

run "reject_mongodb_image_tag" {
  command = plan

  variables {
    mongodb_image_digest = "latest"
  }

  expect_failures = [var.mongodb_image_digest]
}
