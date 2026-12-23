mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_region" {
    defaults = { name = "ap-northeast-2" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

# 사설 주소는 plan 시점에 미정이라 모듈 출력을 고정한다.
override_module {
  target  = module.mongodb
  outputs = { private_ip = "10.42.32.50", data_volume_id = "vol-0123456789abcdef0" }
}

variables {
  aws_account_id                = "123456789012"
  network_availability_zone_ids = ["apne2-az1", "apne2-az2"]
  existing_ecr_repository_name  = "tripadvisor/was-api"
  app_image_tag                 = null
  was_release                   = null
  mongodb_image_digest          = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
  data_replicas                 = ["mongodb"]
}

run "no_mongodb_replica_without_opting_in" {
  command = plan

  variables {
    data_replicas = []
  }

  assert {
    condition = (
      length(module.mongodb_replica) == 0 && length(local.data_replica_asg_names) == 0 &&
      !contains(module.common.internal_connections, "mongodb_to_mongodb")
    )
    error_message = "Without mongodb in data_replicas no replica node or replication rule may be planned."
  }
}

# 규칙의 양 끝과 포트는 modules/common 테스트가 확인한다.
run "replica_opens_only_the_replication_connection" {
  command = plan

  assert {
    condition = toset(module.common.internal_connections) == toset([
      "alb_to_app", "app_to_pgbouncer", "app_to_postgres", "pgbouncer_to_postgres", "mongodb_to_mongodb",
    ])
    error_message = "A MongoDB replica must open only the replication connection."
  }
}

run "core_scales_each_replica" {
  command = plan

  variables {
    data_replicas = ["mongodb", "postgres", "redis"]
    storage_images = {
      postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    nginx_image_digest = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
    redis_image_digest = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
    observability_images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    core_image_digest = "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  }

  override_module {
    target = module.storage
    outputs = {
      pgbouncer_endpoint      = { host = "10.42.32.10", port = 6432 }
      postgres_endpoint       = { host = "10.42.32.20", port = 5432 }
      postgres_data_volume_id = "vol-0123456789abcdef0"
    }
  }

  override_module {
    target  = module.redis
    outputs = { private_ip = "10.42.32.30" }
  }

  override_module {
    target  = module.observability
    outputs = { private_ip = "10.42.16.20", instance_id = "i-0123456789abcdef0", alertmanager_enabled = true }
  }

  assert {
    condition = (
      { for key, value in module.core[0].wiring.environment : key => value if strcontains(key, "ASG") } == {
        AIOPS_ASG_NAMES         = "aiops-host-mongodb-replica,aiops-host-postgres-replica,aiops-host-redis-replica"
        AIOPS_MONGODB_ASG_NAME  = "aiops-host-mongodb-replica"
        AIOPS_POSTGRES_ASG_NAME = "aiops-host-postgres-replica"
        AIOPS_REDIS_ASG_NAME    = "aiops-host-redis-replica"
      }
    )
    error_message = "The core must allow every replica group and know which tier each belongs to."
  }

  assert {
    condition = (
      [
        for statement in jsondecode(aws_iam_role_policy.core_actions[0].policy).Statement : jsonencode(statement)
        if strcontains(jsonencode(statement), "autoscaling")
        ] == [
        jsonencode({ Effect = "Allow", Action = "autoscaling:DescribeAutoScalingGroups", Resource = "*" }),
        jsonencode({
          Effect = "Allow"
          Action = "autoscaling:SetDesiredCapacity"
          Resource = [
            "arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:*:autoScalingGroupName/aiops-host-mongodb-replica",
            "arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:*:autoScalingGroupName/aiops-host-postgres-replica",
            "arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:*:autoScalingGroupName/aiops-host-redis-replica",
          ]
        }),
      ]
    )
    error_message = "The core may only change the desired capacity of the enabled replica groups."
  }
}

run "core_scales_the_mongodb_replica_alone" {
  command = plan

  variables {
    observability_images = {
      prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
      grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    }
    core_image_digest = "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  }

  override_module {
    target  = module.observability
    outputs = { private_ip = "10.42.16.20", instance_id = "i-0123456789abcdef0", alertmanager_enabled = true }
  }

  assert {
    condition = (
      { for key, value in module.core[0].wiring.environment : key => value if strcontains(key, "ASG") } == {
        AIOPS_ASG_NAMES        = "aiops-host-mongodb-replica"
        AIOPS_MONGODB_ASG_NAME = "aiops-host-mongodb-replica"
      }
    )
    error_message = "With only a MongoDB replica the core must still receive its group."
  }

  assert {
    condition = (
      flatten([
        for statement in jsondecode(aws_iam_role_policy.core_actions[0].policy).Statement : statement.Resource
        if statement.Action == "autoscaling:SetDesiredCapacity"
      ]) == ["arn:aws:autoscaling:ap-northeast-2:123456789012:autoScalingGroup:*:autoScalingGroupName/aiops-host-mongodb-replica"]
    )
    error_message = "With only a MongoDB replica the core may only scale the MongoDB replica group."
  }
}

run "reject_replica_without_mongodb" {
  command = plan

  variables {
    mongodb_image_digest = null
  }

  expect_failures = [var.data_replicas]
}

# 멤버 주소는 자기 인터페이스에서 와서 plan에서 미정이다. 대기 노드에는 준비 게이트가 없어 모의 apply로 확인한다.
run "replica_host_wiring" {
  command = apply

  variables {
    data_secret_name             = "aiops/data-other"
    mongodb_data_volume_size_gib = 30
    host_exporter_images = {
      node    = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
      mongodb = "sha256:4444444444444444444444444444444444444444444444444444444444444444"
    }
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

  override_resource {
    target = module.mongodb_replica[0].aws_network_interface.this
    values = { id = "eni-0123456789abcdef0", private_ip = "10.42.32.60" }
  }

  override_resource {
    target = module.mongodb_replica[0].aws_launch_template.this
    values = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }

  assert {
    condition = (
      module.mongodb_replica[0].asg_name == "aiops-host-mongodb-replica" &&
      module.mongodb_replica[0].wiring.image_repository == "tripadvisor/mongodb" &&
      module.mongodb_replica[0].wiring.image_digest == var.mongodb_image_digest &&
      module.mongodb_replica[0].wiring.instance_type == "t3.small" &&
      module.mongodb_replica[0].wiring.subnet_id == "subnet-00000000000000005" &&
      module.mongodb_replica[0].wiring.security_group_ids == toset(["sg-00000000000000005"]) &&
      module.mongodb_replica[0].wiring.ready_command == "docker exec mongodb-replica true"
    )
    error_message = "The member must be a standby group running the image of the primary beside it, ready without waiting for the sync."
  }

  assert {
    condition = module.mongodb_replica[0].wiring.environment == tomap({
      MONGO_REPLSET      = "rs0"
      MONGO_PRIMARY_ADDR = "10.42.32.50:27017"
      MONGO_MEMBER_ADDR  = "10.42.32.60:27017"
    })
    error_message = "The member must join the replica set of the primary under the fixed address of its own interface."
  }

  # 관리자 초기화 변수가 있으면 이미지가 기동을 거부한다.
  assert {
    condition = (
      module.mongodb_replica[0].wiring.secret_name == "aiops/data-other" &&
      module.mongodb_replica[0].wiring.secret_env == tomap({
        MONGO_MONITOR_USER     = "MONGO_MONITOR_USER"
        MONGO_MONITOR_PASSWORD = "MONGO_MONITOR_PASSWORD"
      }) &&
      module.mongodb_replica[0].wiring.secret_files == tomap({ "/run/secrets/mongo-keyfile" = "MONGO_KEYFILE" })
    )
    error_message = "The member must receive only the keyFile and the monitor account, never the root or core accounts."
  }

  assert {
    condition     = module.mongodb_replica[0].wiring.stop_timeout == 40
    error_message = "The member needs 40 seconds to leave the member list and stop."
  }

  assert {
    condition = jsonencode(module.mongodb_replica[0].wiring.exporters) == jsonencode({
      mongodb = {
        image   = "percona/mongodb_exporter@sha256:4444444444444444444444444444444444444444444444444444444444444444"
        port    = 9216
        options = "--env MONGODB_URI=mongodb://127.0.0.1:27017/admin?directConnection=true"
        args    = "--collector.diagnosticdata --collector.replicasetstatus"
        env     = { MONGODB_PASSWORD = "MONGO_MONITOR_PASSWORD", MONGODB_USER = "MONGO_MONITOR_USER" }
      }
      node = {
        image   = "prom/node-exporter@sha256:1111111111111111111111111111111111111111111111111111111111111111"
        port    = 9100
        options = "--pid host --volume /:/host:ro,rslave"
        args    = "--path.rootfs=/host"
        env     = {}
      }
    })
    error_message = "The member must run the node and MongoDB exporters of the primary."
  }

  # 모듈이 대기 노드 설정을 출력하지 않아 소스로 단언한다.
  assert {
    condition = (
      length(module.mongodb_replica) == 1 &&
      can(regex("\\n\\s*standby\\s*=\\s*\\{ metrics_role = \"mongodb\", root_volume_size_gib = var\\.mongodb_data_volume_size_gib \\+ 10 \\}\\n", file("mongodb_replica.tf")))
    )
    error_message = "The member must report as mongodb and have room on its root disk for the data of the primary."
  }
}
