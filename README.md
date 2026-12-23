# AIOps

00sUltimate AIOps 인프라 저장소. AWS 위에 Terraform 으로 인프라를 구성한다.

## 구조

```
bootstrap/             state 용 S3 버킷 + DynamoDB lock 테이블 (자기 state 도 그 버킷에, Actions 수동 실행)
env/                   배포 시 실행하는 루트 모듈 + 배포 값 예시 (backend.hcl · tfvars)
                       환경 분리 (dev/prod) 없음 — env/ 는 하나뿐, workspace 도 없다
modules/common         공용 Security Group · IAM role/policy
modules/network        VPC · 2개 AZ의 서브넷 · 라우팅 · EC2 NAT
modules/loadtest       Session Manager로 접속하는 퍼블릭 서브넷의 k6 부하 테스트 서버 (선택)
modules/compute        ECR · ECS on EC2 · WAS · ALB
modules/storage        PostgreSQL · PgBouncer용 사설 EC2와 암호화 데이터 볼륨
modules/container_host ECR 이미지 컨테이너 하나를 실행하는 사설 EC2 한 대 (Redis 캐시 · Nginx 입구 · MongoDB · 코어에 사용) 또는 스팟 대기 노드 0~1대 (PostgreSQL · Redis 복제본 · MongoDB 멤버)
modules/redis_ha       단일 AZ Redis 캐시 3대 · Sentinel 장애 전환 (선택)
modules/mongodb_ha     단일 AZ MongoDB 로그 저장소 3대 · Replica Set (선택)
modules/observability  Prometheus · Alertmanager · Grafana를 실행하는 사설 EC2 한 대 (선택)
modules/web            기존 S3 웹 번들용 CloudFront · www 별칭 · /api/* 전달 (선택)
```

`network`, `common`, `compute` 모듈과 첫 데이터 계층의 배치 코드, 모니터링 호스트 `observability` 코드가 준비되어 있다.

단계별 개발 진행 상황은 [개발 체크리스트](DEVELOPMENT_CHECKLIST.md)에서 관리한다.
부하 테스트용 EC2의 배포, 접속, 정리 절차는 [k6 Bastion](modules/loadtest/README.md)을 참고한다.
모니터링 호스트를 켜고 접속하는 방법은 [모니터링 호스트](docs/was-monitoring.md)를 참고한다.
코어를 켜고 확인하는 방법은 [코어](docs/core.md)를 참고한다.
Redis 모의 환경은 [Redis HA 구성 및 장애 훈련](modules/redis_ha/README.md)을 참고한다.
MongoDB 모의 환경은 [Replica Set 구성과 볼륨 복구](modules/mongodb_ha/README.md)를 참고한다.

## 사용법

Terraform 버전은 `.terraform-version` 을 따른다.

1. Bootstrap은 GitHub Actions의 **Bootstrap state** 워크플로를 main에서 수동으로 실행해 배포한다. 처음에는 `apply`를 끄고 계획을 확인한 다음 `apply`를 켜고 다시 실행한다. 워크플로가 리소스를 만든 뒤 bootstrap 자신의 상태를 새 버킷의 `bootstrap/terraform.tfstate`로 옮기므로 로컬 상태 파일을 따로 보관하지 않는다. 필요한 GitHub 설정, 키 권한, 실패 시 복구는 [Bootstrap 실행](docs/bootstrap.md)을 따른다.

   버킷, 테이블, 계정은 저장소 Variables `STATE_BUCKET`, `LOCK_TABLE`, `PROJECT_ACCOUNT`에서 읽는다. 다음 단계의 `backend.hcl`에는 같은 값을 각각 `bucket`, `dynamodb_table`, `allowed_account_ids`로 옮기고 `region`은 `ap-northeast-2`로 둔다. 팀원 두 명은 `env/`에서 이 공유 backend를 사용한다. `env/`를 처음 연결할 때는 각 CLI 프로필의 S3와 DynamoDB 접근 권한을 확인한다.

2. 루트 모듈 (`env/`)은 팀의 실제 인프라를 배포하는 진입점이다. 두 팀원은 각자 AWS CLI 프로필을 사용하고 동일한 프로젝트 계정과 상태 경로를 사용한다. 저장소 루트의 PowerShell에서 아래처럼 준비한다. `aiops-profile`은 각자 설정한 CLI 프로필 이름으로 바꾼다.

   ```powershell
   $env:AWS_PROFILE = "aiops-profile"
   aws sts get-caller-identity --query Account --output text
   Copy-Item env/backend.hcl.example env/backend.hcl
   Copy-Item env/terraform.tfvars.example env/terraform.tfvars
   ```

   | 파일 | 설정할 값 |
   | --- | --- |
   | `env/backend.hcl` | 저장소 Variables `STATE_BUCKET`, `LOCK_TABLE`을 `bucket`, `dynamodb_table`에 옮기고 `region`은 `ap-northeast-2`로 둔다. `allowed_account_ids`에 위 명령으로 확인한 프로젝트 계정 ID(`PROJECT_ACCOUNT`와 같은 값)를 문자열로 넣는다. `env/backend.tf`의 `key`는 버킷 안의 공용 상태 경로다. |
   | `env/terraform.tfvars` | 같은 프로젝트 계정 ID를 `aws_account_id`에 넣는다. `region`은 리소스를 배포할 리전이고 `name`, `tags`는 리소스 이름과 분류에 쓰인다. |

   S3 backend는 `init`에서, AWS Provider는 리소스를 관리할 때 각각 로그인한 AWS 계정을 검사한다. `backend.hcl`에서 계정 ID를 지정하고 `terraform.tfvars`에도 같은 값을 적는 이유는 두 설정을 Terraform이 별도로 읽기 때문이다. 두 사람의 프로필 이름은 서로 달라도 된다.

   Bootstrap 배포를 마치고 값과 권한을 확인한 뒤, 각자 공유 backend를 초기화한다. 이미 같은 S3 경로에 연결한 작업 디렉터리에 이 설정을 처음 반영한다면 `init`에 `-reconfigure`를 추가한다. 상태 경로 자체를 변경하는 작업은 별도의 상태 이전 절차로 다룬다.

   ```powershell
   terraform -chdir=env init -backend-config=backend.hcl
   terraform -chdir=env plan -lock-timeout=30s
   ```

`backend.hcl`, `terraform.tfvars`, 상태 파일, 저장된 `*.tfplan`은 Git에서 제외한다.

## 네트워크

VPC의 기본 주소 범위는 `10.42.0.0/16`이다. 두 가용 영역(AZ)에 역할별 서브넷을 하나씩 배치한다. 가용 영역은 리전 안에서 서로 분리된 배포 위치다.

| 서브넷 | 첫 번째 AZ | 두 번째 AZ | 기본 경로 |
| --- | --- | --- | --- |
| Public | `10.42.0.0/24` | `10.42.1.0/24` | Internet Gateway |
| App private | `10.42.16.0/24` | `10.42.17.0/24` | 첫 번째 public 서브넷의 EC2 NAT |
| Data private | `10.42.32.0/24` | `10.42.33.0/24` | 첫 번째 public 서브넷의 EC2 NAT (app과 같은 NAT) |

`env/terraform.tfvars`에서 `network_vpc_cidr`에 다른 IPv4 `/16`을 지정할 수 있다. 기본 설정은 배포 리전의 일반 AZ ID를 정렬해 앞의 두 개를 사용한다. 처음 배포할 때 정해진 AZ 조합을 유지하려면 `network_availability_zone_ids`에 해당 ID 두 개를 기록한다.

선택한 두 AZ 중 첫 번째는 기본 배치 구역(`primary`)이다. NAT와 단일 EC2 호스트는 이 구역에 둔다. 두 번째는 확장 구역(`scale_out`)이다. Public, app, data 서브넷과 라우팅을 준비하고, app private 서브넷은 WAS의 스팟 호스트 그룹(`scale-out`, 0대에서 시작)이 쓴다.

EC2 NAT는 두 app private 서브넷과 두 data private 서브넷에서 시작한 HTTP(80)와 HTTPS(443) 요청을 인터넷으로 전달한다. 다른 포트는 전달하지 않는다. 첫 부팅 때 Amazon Linux 2023에서 IP 포워딩과 주소 변환을 설정한다. AMI 조회를 위해 배포에 사용하는 AWS 권한에 Systems Manager 공개 파라미터의 `ssm:GetParameter`가 필요하다. NAT가 중단되면 app · data 서브넷의 외부 연결이 영향을 받는다. data 서브넷에서 실제로 나가는 호스트는 80 · 443 egress가 열린 Storage(PgBouncer · PostgreSQL) · Redis · Nginx · MongoDB EC2뿐이다.

배포 후 `terraform -chdir=env output network`로 VPC ID, AZ별 서브넷 ID와 `primary` 및 `scale_out` 배치 정보를 확인한다. 기본 app 서브넷에서 HTTPS 연결을 확인하고, 확장 app 서브넷에서도 `scale-out` 호스트가 떠 있을 때 같은 연결을 확인한다. data 서브넷의 라우팅 테이블에는 NAT 인스턴스로 가는 기본 경로가 있다.

## 공통 보안과 관리 접속

`common`은 `network`에서 받아온 VPC에 ALB, WAS, PgBouncer, PostgreSQL의 보안 그룹을 만든다. 내부 연결은 양쪽 보안 그룹에 같은 포트로 허용하며, 상대를 IP 대신 보안 그룹 ID로 지정한다. 확장 AZ의 앱에도 같은 WAS 보안 그룹을 붙일 수 있다.

| 연결 | 허용하는 TCP 포트 |
| --- | --- |
| 인터넷 → ALB | `80`, `443` |
| ALB → WAS | `app_port`, 기본 `8080` |
| WAS → PgBouncer | `6432` |
| WAS → PostgreSQL (Flyway · Spring Batch 메타 직결) | `5432` |
| PgBouncer → PostgreSQL | `5432` |
| WAS → Redis (`redis_image_digest` 지정 시) | `6379` |
| WAS → Nginx (`data_replicas`에 `postgres` 지정 시, 복제본 읽기) | `5433` |
| WAS → Nginx → MongoDB (`was_log_store_enabled = true`일 때, 앱 로그 적재) | `27017` |
| PostgreSQL → PostgreSQL (`data_replicas`에 `postgres` 지정 시, 복제) | `5432` |
| Redis → Redis (`data_replicas`에 `redis` 지정 시, 복제) | `6379` |
| MongoDB → MongoDB (`data_replicas`에 `mongodb` 지정 시, 복제 · 멤버 목록 변경) | `27017` |
| 모니터링 → WAS (`observability_images` 지정 시, 아래 행도 같다) | `8081` |
| 모니터링 → PostgreSQL | `9100`, `9187` |
| 모니터링 → PgBouncer | `9100`, `9127` |
| 모니터링 → Redis (Redis도 켰을 때) | `9100`, `9121` |
| 모니터링 → Nginx (Nginx도 켰을 때) | `9100`, `9113` |
| 모니터링 → MongoDB (MongoDB도 켰을 때) | `9100`, `9216` |
| 모니터링 → 코어 (`core_image_digest` 지정 시, 아래 세 행도 같다) | `8080` |
| 코어 → 모니터링 (Prometheus) | `9090` |
| 코어 → MongoDB | `27017` |
| ALB → 모니터링 (`public_consoles_enabled = true`일 때, 아래 행도 같다) | `3000`, `9090` |
| ALB → 코어 | `8080` |
| 코어 → 외부 웹 (NAT 경유, 부팅 · AWS API · LLM) | `80`, `443` |
| WAS → 외부 웹 | `80`, `443` |
| PgBouncer · PostgreSQL → 외부 웹 (NAT 경유, 부팅 때 패키지 · 이미지 · AWS API) | `80`, `443` |

`nginx_image_digest`를 지정하면 `WAS → Nginx`와 `Nginx → PgBouncer · PostgreSQL · Redis`가 같은 포트(`6432` · `5432` · `6379`)로 추가된다. WAS에서 세 호스트로 직접 가는 규칙은 `nginx_exclusive = true`일 때 없어진다. [Nginx 절](#nginx-데이터-계층의-유일한-입구) 참고.

`mongodb_image_digest`를 지정하면 MongoDB 보안 그룹이 생기고, 모니터링을 켰을 때 모니터링 EC2에서 오는 지표 포트와 코어를 켰을 때 코어 EC2에서 오는 `27017`만 받는다. `was_log_store_enabled = true`면 Nginx에서 오는 `27017`도 받으며, WAS에서 직접 가는 규칙은 없다. `data_replicas`에 `mongodb`를 넣으면 MongoDB 보안 그룹끼리의 `27017`도 열린다.

`app_port`를 바꾸면 이후 WAS와 ALB 대상 그룹의 포트 및 헬스 체크도 같은 값으로 설정한다. 데이터 계층에서 시작하는 내부 연결은 PgBouncer의 PostgreSQL 연결, 위 Nginx의 세 연결과 로그 적재를 켰을 때의 MongoDB 연결, 복제본을 켰을 때의 PostgreSQL · Redis · MongoDB 복제 연결만 허용하고, 외부로는 NAT를 거친 80 · 443만 허용한다. 보안 그룹이 기존 연결의 응답을 허용하므로 응답용 역방향 규칙은 따로 만들지 않는다.

`terraform -chdir=env output common`으로 보안 그룹 ID와 앱 EC2에 붙일 Instance Profile 이름을 확인할 수 있다. 이 프로필에 연결된 역할은 앱 EC2의 SSM Agent에 Systems Manager 관리 권한을 제공한다. 실제 Session Manager 접속에는 SSM Agent, AWS의 Systems Manager 엔드포인트까지 나가는 HTTPS 경로, 팀원의 세션 시작 권한이 필요하다. data private의 관리 접속은 데이터 계층을 구현할 때 정한다.

## Compute 첫 배포

배포 경로는 `ECR 이미지 → ECS 태스크 → ALB`다. ECS를 실행하는 EC2는 두 AZ의 app private 서브넷에 나눈 두 호스트 그룹이다. 첫 번째 AZ의 `primary`는 온디맨드 1대 고정이고, 두 번째 AZ의 `scale-out`은 스팟 0~3대로 0대에서 시작한다. WAS 태스크는 처음에 1개라 평시에는 호스트 · 태스크 · 가용 영역이 모두 하나이며 이중화가 없다. 배치 · 확장 · 스팟 회수 동작은 [WAS 호스트의 확장과 스팟](docs/deployment.md#was-호스트의-확장과-스팟)에 있다. 태스크 수 1은 서비스를 만들 때만 쓰인다. 그 뒤에는 서비스 오토 스케일링이 평균 CPU 60%를 목표로 1~4개 사이에서 조정한다. 최대치 4는 코어가 6까지 올릴 수 있으며, Terraform은 태스크 수와 최대치를 되돌리지 않는다. 두 public 서브넷에 붙은 ALB가 HTTP 요청을 ECS 태스크의 사설 IP로 전달하고 같은 앱 포트의 `app_health_path`를 검사한다.

### 팀 백엔드 연결

`env/was-release.auto.tfvars.json`에 실제 WAS 커밋 태그와 이미지 다이제스트가 지정되어 있다. Terraform은 이 파일을 자동으로 읽으므로 `app_image_tag = null`이어도 ECS 배포를 계획한다. 서울 리전의 기존 `tripadvisor/was-api` 저장소에서 다이제스트가 일치하는지 확인한다. 전체 계획과 [첫 배포 및 HTTPS 전환 절차](docs/deployment.md#was-릴리스)를 먼저 확인한다.

1. 데이터베이스와 서울 리전 Secrets Manager의 `aiops/was` JSON 시크릿을 준비한다. 태스크는 실행 시점에 필요한 키만 읽는다. 기본은 5개이고, `storage_images`를 지정하면 `DB_URL`은 PgBouncer 사설 주소로 자동 설정되어 시크릿에서는 나머지 4개만 읽고, 시크릿 키가 아닌 `DB_DIRECT_URL`(PostgreSQL 직결 주소)도 자동으로 받는다. `data_replicas`에 `postgres`를 지정했을 때만 `DB_READ_URL`(Nginx의 읽기 주소)도 자동으로 받는다.
2. 검토된 WAS 릴리스는 기본적으로 Route 53의 `jihodoo.shop` A 별칭을 ALB에 연결하고 HTTPS 443 리스너를 만든다. 배포 계정에 서울 ACM 발급 인증서와 퍼블릭 호스팅 영역이 있는지 확인하고 수동 계획을 검토한다. HTTP는 `GET /healthz`를 유지하고 그 외 요청을 HTTPS로 보낸다.
3. 인증서가 검증 중이면 `was_https_enabled = false`를 명시해 ALB의 HTTP 상태 점검만 허용한다. 발급 후 이 설정을 제거하거나 `true`로 변경한다. `was_release = null`인 실습 환경에서는 기본적으로 DNS를 생성하지 않는다.

### 임시 WAS 실습

아직 저장소가 없는 독립 환경에서만 `existing_ecr_repository_name = null`, `app_health_path = "/health"`로 아래 절차를 따른다. 실습의 모든 로컬 plan과 apply에 `-var='was_release=null'`을 추가해 검토된 릴리스를 명시적으로 제외한다. 기존 운영 환경에서 같은 옵션을 사용하면 ECS 삭제가 계획될 수 있다. Terraform 관리 저장소에는 삭제 보호를 적용한다.

**`examples/temporary-was`는 ALB와 ECS 사이의 연결을 확인하기 위한 임시 WAS다.** `/`는 서비스 식별용 JSON을, `/health`는 HTTP 200을 반환한다. 나중에 실제 애플리케이션을 새 태그로 같은 ECR에 올려 전환한다. 실제 이미지도 Linux `amd64`에서 실행되고 `app_port`와 `/health`에 응답해야 한다.

1. AWS에 처음 적용할 때는 `env/terraform.tfvars`의 `app_image_tag = null`을 유지한다. `terraform plan`과 `apply`로 ECR을 준비한다. 이때 Compute의 ECS, EC2 워커, ALB는 생성되지 않는다.
2. Docker가 설치된 머신에서 프로젝트 AWS 프로필로 로그인한 다음 임시 이미지를 빌드하고 올린다. `--region`은 `env/terraform.tfvars`의 배포 리전과 맞춘다. ECR의 태그는 덮어쓸 수 없으므로 다시 빌드할 때는 새 태그를 쓴다.

   ```powershell
   $compute = terraform -chdir=env output -json compute | ConvertFrom-Json
   $repository = $compute.repository_url
   $registry = ($repository -split '/')[0]
   $tag = 'temporary-was-v1'
   aws ecr get-login-password --region ap-northeast-2 | docker login --username AWS --password-stdin $registry
   docker build --platform linux/amd64 --tag "${repository}:$tag" examples/temporary-was
   docker push "${repository}:$tag"
   ```

3. `env/terraform.tfvars`에 `app_image_tag = "temporary-was-v1"`을 설정하고 `plan`을 확인한 뒤 적용한다. Terraform은 올린 이미지의 다이제스트를 조회해 태스크 정의에 사용한다. 이후 ALB DNS 주소에서 응답과 헬스 체크를 확인한다.

   ```powershell
   $compute = terraform -chdir=env output -json compute | ConvertFrom-Json
   curl.exe --fail "http://$($compute.alb_dns_name)/"
   curl.exe --fail "http://$($compute.alb_dns_name)/health"
   ```

AWS에서 처음 적용할 때는 ECS 서비스에 필요한 서비스 연결 역할을 AWS가 생성할 수 있는지 확인한다. 임시 WAS 실습에서는 HTTP로 연결을 확인한다.

## PostgreSQL 배치 기반

`storage`는 기본 AZ의 Data private 서브넷에 PostgreSQL과 PgBouncer용 EC2를 한 대씩 배치한다. 기존 Common 보안 그룹으로 `WAS → PgBouncer:6432 → PostgreSQL:5432`와 WAS의 PostgreSQL 직결 `5432`에 필요한 트래픽을 허용한다. 두 EC2는 표준 Amazon Linux 2023으로 시작해 부팅 때 Docker를 설치하고, ECR의 `tripadvisor/postgres` · `tripadvisor/pgbouncer` 이미지(DockerSource 저장소에서 빌드)를 다이제스트로 받아 systemd 서비스로 실행한다. 패키지 · 이미지 · AWS API 호출은 app 서브넷과 같은 NAT 인스턴스(80 · 443)를 거친다. 관리 접속은 보류한다.

기본값인 `storage_images = null`에서는 Storage 리소스를 만들지 않는다. 배포할 때는 두 이미지를 서울 리전 ECR에 게시한 뒤 다이제스트를 `env/terraform.tfvars`에 입력한다. 아래 다이제스트는 형식을 보여주는 예시다. plan은 두 다이제스트가 ECR에 있는지 조회하고, 없으면 실패한다.

```hcl
storage_images = {
  postgres  = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  pgbouncer = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
}
storage_exporter_images = {
  node      = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
  postgres  = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
  pgbouncer = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
}
postgres_data_volume_size_gib = 20
```

- **DB 계정**: 두 EC2가 부팅할 때마다 `was_secret_name` 시크릿(기본 `aiops/was`)의 `DB_USERNAME` · `DB_PASSWORD`를 읽어 앱 계정으로 쓴다. Terraform은 시크릿 ARN만 다루고 값은 user data · 상태 · 로그에 남지 않는다. 이미지가 요구하는 나머지 계정 중 `postgres` 관리자와 PgBouncer `pgstats`의 비밀번호는 호스트에서 무작위로 만든다. `DB_USERNAME`이 이 둘이나 아래 `replicator` · `pgmonitor`와 같으면 부팅이 실패한다. DB 이름은 `was_db_name`이다.
- **복제 · 모니터 계정**: PostgreSQL EC2는 데이터 계층 시크릿(`data_secret_name`, 기본 `aiops/data`)의 `PG_REPLICATION_PASSWORD`를 `replicator`, `PG_MONITOR_PASSWORD`를 `pgmonitor`의 비밀번호로 쓴다. 키가 없거나 비어 있으면 부팅이 `FAIL secret`으로 끝난다. DB 컨테이너가 시작될 때마다 `aiops-postgres-accounts` 서비스가 두 계정의 비밀번호를 시크릿 값으로 맞추므로 이미 초기화된 볼륨에도 반영된다. 실패하면 부팅은 `FAIL accounts`로 끝나고, 재부팅 뒤의 실패는 이 서비스가 계속 재시도하며 journal에 남긴다. 시크릿 값을 바꾸면 DB 컨테이너가 다음에 시작될 때(재부팅 · 컨테이너 재시작 · 크래시 뒤 자동 재시작) 반영되므로, 시크릿만 먼저 바꿔 두면 예고 없는 DB 재시작 때 비밀번호가 바뀌어 옛 값을 쓰는 복제본 · 원격 수집기의 인증이 깨질 수 있다.
- **지표 수집기**: `storage_exporter_images`에 다이제스트를 넣은 수집기만 뜬다. 두 호스트의 node(9100), PostgreSQL 호스트의 postgres(9187), PgBouncer 호스트의 pgbouncer(9127)이고 이미지는 DockerSource의 수집기 정의와 같은 공개 이미지다. 준비 게이트 뒤에 별도 systemd 서비스로 시작하므로 수집기의 pull · 기동 실패는 `READY`를 막지 않고 30초마다 재시도한다. postgres · pgbouncer 수집기는 본체 서비스와 함께 멈추고 다시 시작한다. 수집기 포트는 모니터링을 켰을 때 모니터링 EC2에서만 닿는다. 켠 수집기는 EC2 태그에도 적힌다([지표 수집기와 수집 대상 태그](#지표-수집기와-수집-대상-태그)).
- **DB 비밀번호 변경 주의**: 앱 계정과 DB는 데이터 볼륨의 첫 초기화 때만 만들어진다. 그 뒤 시크릿의 `DB_PASSWORD`만 바꾸면 PostgreSQL 계정은 예전 비밀번호로 남고, PgBouncer는 다음 재시작부터 새 비밀번호로 접속해 인증이 깨진다. 비밀번호를 바꾸려면 PostgreSQL 계정도 같은 값으로 바꿔야 한다.
- **데이터 볼륨**: PostgreSQL용 암호화 EBS는 EC2와 별개로 관리하고 같은 AZ의 PostgreSQL EC2에만 연결한다. 부팅 스크립트는 파일시스템이 없을 때만 만들고 `/srv/postgres/pgdata`를 PGDATA로 쓴다. 볼륨이 마운트되지 않으면 컨테이너를 시작하지 않는다. 볼륨을 삭제하거나 교체하면 AWS가 마지막 스냅샷을 남긴다(`final_snapshot`). 스냅샷은 자동으로 지워지지 않으므로 필요 없으면 직접 정리한다.
- **준비 게이트**: 각 EC2는 단계별 실패와 완료를 시리얼 콘솔에 `AIOPS-STORAGE <역할> FAIL <단계>` · `READY` 줄로 남긴다. apply는 호스트별 게이트로 각 EC2가 `READY`를 남길 때까지 최대 15분 기다리고(교체된 호스트만 다시 기다린다), 실패 줄이나 시간 초과면 단계 이름과 함께 실패한다. PostgreSQL은 앱 계정으로 자기 사설 IP에 `SELECT 1`이 되고 복제 · 모니터 계정의 비밀번호가 반영되어야, PgBouncer는 6432를 수신해야 준비된 것으로 본다. WAS 작업 정의와 서비스는 이 게이트 뒤에 만들어진다. 부팅 로그는 EC2의 `/var/log/aiops-storage.log`에 있다.
- **AMI와 교체**: 처음 만들 때의 최신 AL2023을 쓰고 이후 AMI 갱신은 무시한다(DB 호스트가 교체되지 않게). user data가 바뀌면 EC2가 교체되고 데이터는 볼륨에 남는다.
  - 두 호스트가 함께 교체되는 변경: 부팅 템플릿(`modules/storage/bootstrap.sh.tftpl`) · `credentials.py` 수정, `region` · `was_secret_name` · `was_db_name` · `data_secret_name` 변경, `storage_exporter_images`의 `node` · `postgres` 변경, `storage_boot_generation` 증가, PostgreSQL 이미지 다이제스트 변경(PostgreSQL이 교체되면 PgBouncer도 새 주소를 받아 교체된다).
  - PgBouncer만 교체되는 변경: PgBouncer 이미지 다이제스트, `storage_exporter_images`의 `pgbouncer` 변경.
- **부팅 실패 뒤 복구**: 부팅 스크립트는 인스턴스마다 한 번만 돈다. 일시 오류는 스크립트가 몇 번 다시 시도하지만, 그래도 `FAIL` 줄이 남으면 같은 인스턴스로는 다음 apply도 실패한다. 원인을 고친 뒤 `storage_boot_generation`을 1 올려 다시 적용하면 두 호스트가 새로 만들어지고 데이터 볼륨은 유지된다.
- **삭제 뒤 다시 올리기**: PostgreSQL은 destroy가 남긴 가장 최근 스냅샷에서 볼륨을 만들어 데이터를 이어 쓰고, 스냅샷이 없으면 빈 볼륨에서 앱 계정과 DB를 처음부터 만든다. MongoDB는 스냅샷을 복원하지 않고 빈 볼륨으로 시작한다.
- **선행 조건**: 두 이미지의 ECR 게시, `aiops/data` 시크릿의 두 비밀번호 키, 배포 계정 정책에 `aiops/data`의 `secretsmanager:DescribeSecret`, 새 역할(`aiops-storage-*`)의 `iam:PassRole`, 두 저장소의 `ecr:DescribeRepositories` · `ecr:DescribeImages`, 준비 게이트의 `ec2:GetConsoleOutput`. 자세한 것은 [배포 문서](docs/deployment.md#storage-선행-조건).

배포 후 `terraform -chdir=env output storage`로 두 EC2의 사설 주소와 포트, PostgreSQL 데이터 볼륨 ID를 확인할 수 있다. 검토된 WAS 릴리스는 PgBouncer 주소를 `DB_URL`로, PostgreSQL 주소를 `DB_DIRECT_URL`로 자동으로 받는다(Nginx를 켜면 둘 다 Nginx 주소). `data_replicas`에 `postgres`를 지정했을 때만 Nginx의 `5433` 주소를 `DB_READ_URL`로 더 받는다. 고가용성 · 백업 일정 · 지표를 모으는 모니터링 서버는 이 구성에 포함하지 않는다.

## Redis 캐시 (컨테이너 호스트)

`modules/container_host`는 표준 Amazon Linux 2023 EC2 한 대가 부팅 때 ECR 이미지를 다이제스트로 받아 systemd + Docker(`--network host`)로 실행하는 범용 모듈이다. 컨테이너 환경 변수는 평문 값(user data에 기록)과 Secrets Manager JSON 시크릿의 키(컨테이너를 시작할 때마다 호스트가 읽고 user data · 상태에는 ARN만 남는다)로 나눠 받는다. EC2 역할 · 인스턴스 프로필 이름은 `aiops-host-<이름>`이고 그 이미지의 pull과 지정한 시크릿 읽기만 허용한다. 시크릿을 지정하지 않으면 읽기 권한도 조회도 없다. 필요하면 시크릿 값을 읽기 전용 파일로 넘기고(`secret_files`), EC2가 교체돼도 남는 암호화 EBS 볼륨을 붙이고(`data_volume`, 삭제할 때 스냅샷), 컨테이너 종료 유예를 늘리고(`stop_timeout`, 기본 30초), 지표 수집기를 함께 띄우고(`exporters`), 네트워크 인터페이스를 따로 둬 EC2가 교체돼도 사설 IP를 유지할 수 있다(`stable_address`). 준비 게이트 · AMI · 교체 규칙은 Storage와 같다(시리얼 콘솔의 `AIOPS-STORAGE <이름> FAIL <단계>` · `READY` 줄, 부팅 로그 `/var/log/aiops-storage.log`, 게이트는 `modules/storage/wait-ready.sh`를 그대로 쓴다).

`standby`를 주면 EC2 한 대 대신 대기 노드를 만든다. 따로 둔 네트워크 인터페이스를 기본 인터페이스로 쓰는 launch template과 최소 0 · 최대 1 · 처음 0대인 Auto Scaling 그룹(`asg_name`, 이름은 `aiops-host-<이름>`)이며, 노드는 항상 스팟 인스턴스다. env에서는 [PostgreSQL 복제본](#postgresql-복제본-대기-노드) · [Redis 복제본](#redis-복제본-대기-노드) · [MongoDB 비투표 멤버](#mongodb-비투표-멤버-대기-노드)가 쓴다.

- **주소**: 노드가 0대일 때도 `stable_ip`로 정해져 있다. 그룹의 AZ는 `subnet_id`에서 읽는다. 노드가 떠 있을 때 `subnet_id`를 바꾸려면 먼저 0대로 내린다(기본 인터페이스는 떠 있는 노드에서 분리되지 않는다).
- **노드 수**: Terraform 밖에서 조절하고 Terraform은 되돌리지 않는다. 준비 게이트가 없으므로 apply가 성공해도 노드가 준비됐다는 뜻은 아니다.
- **데이터**: 남지 않는다. `data_volume`과 함께 주면 plan이 실패한다.
- **교체**: launch template이 바뀌면 instance refresh가 노드를 교체하고, 그동안 0대가 될 수 있다. 종료와 시작의 순서는 보장되지 않아 옛 노드가 인터페이스를 놓기 전에는 새 노드의 시작이 실패할 수 있으며, 그룹의 재시도에 맡긴다(실제 AWS에서는 아직 확인하지 않았다). 새 AMI만으로는 교체되지 않는다.
- **스팟 중단**: AWS가 노드를 회수하면 그룹이 같은 주소로 다시 띄우려고 시도하지만, 스팟 용량이 없으면 0대로 남는다. 계정에 `AWSServiceRoleForEC2Spot` 서비스 연결 역할이 있어야 한다.
- **지표**: 수집 대상 역할(`MetricsRole`)은 이름이 아니라 `standby.metrics_role`이다. primary와 같은 값을 준다.

env는 이 모듈로 Redis 한 대를 기본 AZ의 Data private 서브넷에 올린다. 기본값인 `redis_image_digest = null`이면 Redis EC2 · 보안 그룹 · WAS의 Redis 설정을 모두 만들지 않는다.

```hcl
redis_image_digest    = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
data_secret_name      = "aiops/data"
redis_boot_generation = 0
```

- **비밀번호**: Redis EC2는 `data_secret_name` 시크릿(기본 `aiops/data`)의 `REDIS_PASSWORD`로 인증을 켠다. 검토된 WAS 릴리스는 Redis 사설 주소를 `REDIS_HOST`로, `6379`를 `REDIS_PORT`로 받고 `REDIS_PASSWORD`는 `aiops/was` 시크릿에서 읽는다. 두 시크릿의 `REDIS_PASSWORD`는 같은 값이어야 한다.
- **보안 그룹**: Common의 `redis` 보안 그룹은 app 보안 그룹에서 오는 6379만(Nginx를 켜면 Nginx 보안 그룹도, `nginx_exclusive = true`면 Nginx 보안 그룹만) 받고, 모니터링을 켜면 모니터링 EC2에서 오는 `9100` · `9121`도 받는다. 밖으로는 부팅용 80 · 443 egress만 연다. `data_replicas`에 `redis`를 넣으면 `redis` 보안 그룹끼리의 6379 ingress · egress가 더 생긴다.
- **준비 확인**: 컨테이너 안에서 비밀번호로 인증한 `redis-cli ping`이 `PONG`을 돌려줘야 준비된 것으로 본다. WAS 작업 정의는 이 게이트 뒤에 만들어진다.
- **데이터**: 목록 캐시 전용이라 영속화하지 않는다. 다이제스트 변경 · `redis_boot_generation` 증가 · 부팅 템플릿 수정으로 EC2가 교체되면 캐시는 빈 상태로 시작하고, WAS는 새 주소를 받아 태스크가 교체된다. 교체되는 동안(옛 EC2 삭제 → 새 EC2 준비 → WAS 작업 정의 갱신) WAS는 사라진 주소를 가리켜 캐시 조회가 실패하고 DB로 조회한다.
- **선행 조건**: `tripadvisor/redis` 이미지 게시, 두 시크릿의 `REDIS_PASSWORD`, 배포 계정 정책 추가. 자세한 것은 [배포 문서](docs/deployment.md#redis-선행-조건).

배포 후 `terraform -chdir=env output redis`로 Redis 사설 주소와 포트를 확인할 수 있다.

## Nginx (데이터 계층의 유일한 입구)

`nginx_image_digest`를 지정하면 같은 컨테이너 호스트 모듈로 Nginx 한 대를 Data private 서브넷에 올리고, WAS는 데이터 계층에 이 주소로만 접속한다. `postgres_ha` · `redis_ha` · `mongodb_ha`는 예외다. 이 모듈들을 켜면 앱 보안 그룹에서 오는 규칙을 각자 따로 만들어 Nginx를 거치지 않는다. Nginx는 부하 분산이 아니라 WAS 서브넷과 DB 서브넷을 나누는 입구이며, 업스트림은 포트마다 하나로 고정이다(복제본을 켰을 때의 `5433`만 예비가 있다). 기본값 null이면 Nginx 리소스가 없고 WAS는 세 호스트에 직접 접속한다. Nginx 이미지는 세 업스트림이 모두 있어야 기동하므로 `storage_images`나 `redis_image_digest`가 null이면 plan이 실패한다.

```hcl
nginx_image_digest    = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
nginx_exclusive       = false
nginx_boot_generation = 0
```

| Nginx 포트 | 업스트림 | WAS 설정 |
| --- | --- | --- |
| `6432` | PgBouncer | `DB_URL` |
| `5432` | PostgreSQL | `DB_DIRECT_URL` |
| `6379` | Redis | `REDIS_HOST` · `REDIS_PORT` |
| `5433` (`data_replicas`에 `postgres` 지정 시) | PostgreSQL 복제본, 연결되지 않으면 PgBouncer | `DB_READ_URL` |
| `27017` (`was_log_store_enabled = true`일 때) | MongoDB | 아직 없음 |

- **보안 그룹**: Nginx는 WAS에서 오는 위 표의 포트와, 모니터링을 켰을 때 모니터링 EC2에서 오는 `9100` · `9113`만 받는다. 이미지의 상태 포트 `8081`은 호스트에서 수신하지만 여는 규칙이 없어 밖에서 닿지 않는다. WAS에서 PgBouncer · PostgreSQL · Redis로 직접 가는 규칙은 `nginx_exclusive = true`로 따로 적용할 때 없어진다.
- **준비 확인**: 위 표의 포트를 수신하는지만 본다. DB가 잠깐 내려가 있어도 Nginx는 뜨지만, 업스트림 주소나 보안 그룹이 틀려도 `READY`가 된다. 로그 적재를 켰을 때의 MongoDB 업스트림(`27017`)도 같아서, 틀려도 `READY`다. DB 경로의 오류는 WAS 태스크가 안정되지 않는 것으로 드러난다. Redis 경로의 오류는 드러나지 않는다. 앱이 Redis 실패를 무시하고 DB로 조회하므로 `/healthz`는 200이다. 그래서 전환 때 앱 로그로 따로 확인한다.
- **단일 장애점과 교체**: Nginx가 멈추면 WAS는 DB와 Redis를 모두 잃는다. PgBouncer · PostgreSQL · Redis 중 하나만 교체돼도 업스트림 주소가 바뀌어 Nginx가, 이어서 WAS 태스크가 교체된다. 옛 Nginx를 먼저 지우므로 새 Nginx가 준비되고 WAS가 새 주소로 옮겨갈 때까지 중단된다. 즉 Nginx를 켠 뒤에는 Redis 교체도 캐시만의 문제가 아니라 DB 중단이 된다.
- **전환**: 다이제스트 지정과 `nginx_exclusive = true`를 두 번으로 나눠 적용한다. WAS 배포가 롤백되면 옛 태스크가 직접 주소를 쓰기 때문이다. 순서와 선행 조건은 [배포 문서](docs/deployment.md#nginx-전환).

배포 후 `terraform -chdir=env output nginx`로 Nginx 사설 주소를 확인할 수 있다.

## PostgreSQL 복제본 (대기 노드)

`data_replicas = ["postgres"]`를 지정하면 컨테이너 호스트 모듈의 대기 노드로 스트리밍 복제본을 Data private 서브넷에 준비하고, WAS의 읽기 전용 트랜잭션을 Nginx의 `5433`으로 보낸다. `storage_images`와 `nginx_image_digest`가 있어야 하며 아니면 plan이 실패한다. 기본값은 빈 목록이고, 받는 값은 `postgres`, [`redis`](#redis-복제본-대기-노드), [`mongodb`](#mongodb-비투표-멤버-대기-노드)다.

- **노드 수**: 0대로 시작한다. 코어(`core_mode = "AUTO"`)나 사람이 Auto Scaling 그룹 `aiops-host-postgres-replica`의 원하는 수를 1로 올려야 뜬다. 코어가 올리려면 `core_llm`과 `storage_exporter_images`의 `postgres` · `node` 수집기도 켜져 있어야 한다. 0대일 때 `5433`은 PgBouncer를 거쳐 primary로 간다.
- **데이터**: primary와 같은 이미지가 뜰 때마다 `pg_basebackup`으로 전체를 다시 받아 루트 디스크(`postgres_data_volume_size_gib` + 10GiB)에 둔다. 컨테이너만 재시작해도 다시 받는다.
- **읽기의 한계**: Nginx는 복제 지연을 보지 않으므로 방금 쓴 값이 읽히지 않을 수 있다. 복제본 연결은 PgBouncer를 거치지 않아 복제본의 `max_connections`(100)를 직접 쓴다.
- **지표**: `storage_exporter_images`의 `node` · `postgres`를 켜면 복제본에도 뜨고 같은 `postgres` 역할로 수집된다.
- **켜는 순서 · 중단 · 복구**: [배포 문서](docs/deployment.md#postgresql-복제본).

## Redis 복제본 (대기 노드)

`data_replicas`에 `redis`를 넣으면 컨테이너 호스트 모듈의 대기 노드(`t3.small`)로 Redis 복제본을 Data private 서브넷에 준비한다. `redis_image_digest`가 있어야 하며 아니면 plan이 실패한다. Nginx는 필요 없다. primary와 같은 이미지 · 보안 그룹 · `REDIS_PASSWORD`를 쓰고, primary의 사설 주소를 `REDIS_PRIMARY_HOST`로 받는다.

- **노드 수**: 0대로 시작한다. 코어(`core_mode = "AUTO"`)나 사람이 Auto Scaling 그룹 `aiops-host-redis-replica`의 원하는 수를 1로 올려야 뜬다.
- **알려진 한계**: 복제만 한다. 앱은 Redis 주소를 하나만 받으므로 WAS와 Nginx는 바뀌지 않고, 복제본이 떠도 primary의 읽기 부하는 줄지 않는다. 앱의 캐시 읽기 분리는 TripAdvisor 쪽 별도 작업이다. 자동 승격도 없다.
- **데이터**: 영속화하지 않는다. 노드가 새로 뜨면 primary에서 다시 받는다.
- **지표**: `host_exporter_images`의 `node` · `redis`를 켜면 복제본에도 뜨고 같은 `redis` 역할로 수집된다.
- **켜기 · 확인 · 복구**: [배포 문서](docs/deployment.md#redis-복제본).

## MongoDB (코어 저장소)

`mongodb_image_digest`를 지정하면 같은 컨테이너 호스트 모듈로 MongoDB 한 대(`t3.small`, 단일 멤버 replica set `rs0`)를 Data private 서브넷에 올린다. 기본값 null이면 EC2 · 데이터 볼륨 · 보안 그룹이 없다. 3대 모의 환경인 `mongodb_ha`와는 별개다.

```hcl
mongodb_image_digest         = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
mongodb_data_volume_size_gib = 20
mongodb_boot_generation      = 0
```

- **계정**: `data_secret_name` 시크릿(기본 `aiops/data`)의 `MONGO_*` 키에서 관리자 · 모니터 · 코어 계정과 keyFile을 읽는다. 키가 없거나 비어 있으면 부팅이 `FAIL secret`으로 끝나고, 사유는 부팅 로그에 키 이름으로 남는다. 코어 계정은 `aiops` DB에만 읽기 · 쓰기 권한을 가진다. 접속 주소는 `mongodb://<코어 계정>@<사설 주소>:27017/aiops`다.
- **앱 로그 적재**: `was_log_store_enabled = true`면 `MONGO_LOG_USER` · `MONGO_LOG_PASSWORD` 키도 읽어 `aiops.app_logs`에 넣기만 하는 계정과 크기 상한이 있는 컬렉션을 만든다. 상한은 `was_log_store_capped_bytes`(기본 5GiB, 1MiB 이상이고 데이터 볼륨의 절반 이하)이고 넘으면 오래된 로그부터 지워진다. `nginx_image_digest`와 `mongodb_image_digest`가 모두 있어야 하며 아니면 plan이 실패한다. 켜는 순서와 중단 구간은 [배포 문서](docs/deployment.md#앱-로그-적재-경로).
- **비밀번호 교체**: 모니터 · 코어 · 로그 비밀번호는 시크릿을 바꾸고 `mongodb_boot_generation`을 1 올려 적용하면 반영된다. 관리자 비밀번호는 빈 볼륨에서 처음 뜰 때만 정해진다. 시크릿 값만 바꾸면 다음 부팅이 `FAIL ready`로 끝나므로 DB에서 먼저 바꾼다. 모니터 비밀번호를 시크릿에서 바꾸고 `mongodb_boot_generation`을 올리기 전에 MongoDB 컨테이너가 다시 시작되면(재부팅 · 컨테이너 재시작 · 크래시 뒤 자동 재시작) 수집기만 새 값을 받아 인증이 깨지고 그때부터 MongoDB 지표가 끊긴다.
- **준비 확인**: 이미지의 `rs-init.sh`가 EC2의 사설 IP로 replica set을 초기화하고(이미 됐으면 건너뛴다), 쓰기 가능한 PRIMARY를 찾아 관리자 외의 계정(로그 적재를 켰으면 로그 컬렉션도)을 맞춰야 준비된 것으로 본다. 로그 적재를 켰을 때 이미지가 이를 지원하지 않으면 준비 확인이 실패한다.
- **보안 그룹**: 부팅용 80 · 443 egress를 열고, 모니터링을 켜면 모니터링 EC2에서 오는 지표 포트(9100 · 9216)를, 코어를 켜면 코어 EC2에서 오는 27017을, 로그 적재를 켜면 Nginx에서 오는 27017을 받는다. `data_replicas`에 `mongodb`를 넣으면 `mongodb` 보안 그룹끼리의 27017 ingress · egress가 더 생긴다.
- **데이터와 주소**: 데이터는 별도 암호화 EBS 볼륨에 저장하고 사설 IP는 별도 네트워크 인터페이스에 고정한다. 둘 다 EC2가 교체돼도 남으므로 replica set이 같은 데이터와 멤버 주소로 다시 PRIMARY가 된다. 교체되는 동안에는 MongoDB가 중단된다.
- **한계**: replica set은 등록된 멤버 주소로만 뜬다. `mongodb_image_digest`를 null로 되돌리면 볼륨과 인터페이스가 삭제되고 마지막 스냅샷만 남는다. 다시 켜면 빈 볼륨과 새 주소로 시작한다. 스냅샷을 복원하면 옛 주소가 등록돼 있어 멤버 주소를 직접 고쳐야 하고, 서브넷 변경으로 인터페이스가 교체될 때도 같다.
- **선행 조건**: `tripadvisor/mongodb` 이미지 게시, 시크릿의 `MONGO_*` 키, 배포 계정 정책 추가. 자세한 것은 [배포 문서](docs/deployment.md#mongodb-선행-조건).

배포 후 `terraform -chdir=env output mongodb`로 사설 주소 · 포트와 데이터 볼륨 ID를 확인할 수 있다.

## MongoDB 비투표 멤버 (대기 노드)

`data_replicas`에 `mongodb`를 넣으면 컨테이너 호스트 모듈의 대기 노드(`t3.small`)로 MongoDB의 두 번째 멤버를 Data private 서브넷에 준비한다. `mongodb_image_digest`가 있어야 하며 아니면 plan이 실패한다. primary와 같은 이미지 · 보안 그룹 · keyFile을 쓴다. primary의 주소는 `MONGO_PRIMARY_ADDR`로, 멤버 목록에 넣을 자기 고정 주소는 `MONGO_MEMBER_ADDR`로 받는다(둘 다 `<사설 주소>:27017`).

- **노드 수**: 0대로 시작한다. 코어(`core_mode = "AUTO"`)나 사람이 Auto Scaling 그룹 `aiops-host-mongodb-replica`의 원하는 수를 1로 올려야 뜬다.
- **합류와 이탈**: 뜨면 투표권 없는 멤버(`votes: 0`, `priority: 0`)로 스스로 합류하고, 컨테이너가 종료 신호를 받으면 멤버 목록에서 빠진 뒤 내려간다. 그래서 종료 유예가 40초다. 투표권이 없어 이 노드가 갑자기 사라져도 primary의 쓰기와 선출에는 영향이 없다.
- **알려진 한계**: 복제만 한다. 앱(코어)은 primary만 쓰므로 멤버가 떠도 primary의 읽기 부하는 줄지 않는다. 자동 승격도 없다.
- **계정**: 관리자 · 코어 계정은 넘기지 않는다. 계정은 복제로 따라오며, 관리자 초기화 변수가 있으면 이미지가 기동을 거부한다. 시크릿에서는 keyFile과 지표 수집용 모니터 계정만 받는다.
- **데이터**: 루트 디스크(`mongodb_data_volume_size_gib` + 10GiB)에 두고 남기지 않는다. 노드나 컨테이너가 새로 뜨면 primary에서 전체를 다시 받는다.
- **지표**: `host_exporter_images`의 `node` · `mongodb`를 켜면 멤버에도 뜨고 같은 `mongodb` 역할로 수집된다.
- **켜기 · 확인 · 복구**: [배포 문서](docs/deployment.md#mongodb-비투표-멤버).

## 코어 (infcore)

`core_image_digest`를 지정하면 같은 컨테이너 호스트 모듈로 코어 한 대(`t3.small`)를 기본 AZ의 App private 서브넷에 올리고, Alertmanager의 웹훅을 코어로 연결한다. `observability_images`와 `mongodb_image_digest`가 있어야 하며, 기본값 null이면 EC2 · 권한 · 보안 그룹이 없다.

```hcl
core_image_digest    = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
core_mode            = "DRY_RUN"
core_boot_generation = 0
```

- **모드**: 기본값 `DRY_RUN`은 판단만 기록한다. `AUTO`는 WAS 서비스와 복제본 노드 수를 실제로 조정하고 `OFF`는 알림을 무시한다.
- **조치 권한**: 이름이 정해진 WAS 서비스의 조회 · 태스크 수 조정, 그 서비스의 오토 스케일링 대상 갱신(최대치 조정용), 그 클러스터의 태스크 중지, 오토 스케일링 대상과 대상 그룹 상태 조회뿐이다. `data_replicas`를 지정하면 그 복제본 그룹의 원하는 수 변경과 Auto Scaling 그룹 조회가 더해진다. EC2 재부팅 권한은 없다.
- **접속**: 모니터링 EC2에서 오는 `8080`만 받는다. `public_consoles_enabled = true`일 때만 ALB에서 오는 `8080`도 받고, 콘솔을 `https://core.jihodoo.shop`(GET만)으로 연다. [운영 화면 공개](docs/was-monitoring.md#운영-화면-공개).
- **켜기 · 확인 · 비밀값 교체**: [코어](docs/core.md). 이미지 · 시크릿 · 권한은 [배포 문서](docs/deployment.md#코어-선행-조건).

배포 후 `terraform -chdir=env output core`로 사설 주소와 포트를 확인할 수 있다.

## 지표 수집기와 수집 대상 태그

Redis · Nginx · MongoDB EC2의 지표 수집기는 `host_exporter_images`에 다이제스트를 넣은 것만 뜬다. Storage의 `storage_exporter_images`와는 별개 변수다. 아래 다이제스트는 형식을 보여주는 예시다. 이미지는 DockerSource의 수집기 정의와 같은 공개 이미지이며, 아래 버전의 실제 다이제스트는 `env/terraform.tfvars.example`에 있다. 켜지 않은 EC2의 수집기 다이제스트는 오류 없이 무시된다.

```hcl
host_exporter_images = {
  node    = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
  redis   = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
  nginx   = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
  mongodb = "sha256:4444444444444444444444444444444444444444444444444444444444444444"
}
```

| 수집기 | EC2 | 포트 | 이미지 | 읽는 계정 |
| --- | --- | --- | --- | --- |
| `node` | 세 EC2 모두 | `9100` | `prom/node-exporter:v1.13.1` | 없음 |
| `redis` | Redis | `9121` | `oliver006/redis_exporter:v1.99.0` | `REDIS_PASSWORD` |
| `nginx` | Nginx | `9113` | `nginx/nginx-prometheus-exporter:1.5.4` | 없음 (`8081`의 상태 페이지) |
| `mongodb` | MongoDB | `9216` | `percona/mongodb_exporter:0.55.0` | `MONGO_MONITOR_USER` · `MONGO_MONITOR_PASSWORD` |

- **교체**: 다이제스트를 넣거나 바꾸거나 빼면 user data가 바뀌어 그 수집기가 도는 EC2가 교체된다. `node`는 세 EC2를 모두 교체한다. Redis EC2가 교체되면 새 주소 때문에 Nginx EC2도 교체된다. 비워 두면 EC2는 그대로다.
- **준비 게이트**: `READY` 뒤에 별도 systemd 서비스(`aiops-<수집기>-exporter`)로 시작하므로 수집기의 pull · 기동 실패는 배포를 막지 않고 30초마다 재시도한다. 본체 이름과 같은 수집기는 본체 서비스와 함께 멈추고 다시 시작한다.
- **비밀**: 수집기에는 자기 계정만 담은 env 파일(`/run/aiops-host/<수집기>-exporter.env`, 0600)을 넘긴다. user data · 로그 · 프로세스 인자에는 남지 않지만, 본체 컨테이너와 마찬가지로 EC2의 root는 `docker inspect`로 볼 수 있다. Redis 수집기의 `/scrape`는 요청이 지정한 주소로 비밀번호를 보내므로 꺼 둔다. 모듈의 `exporters`가 `secret_env`에 없는 변수를 가리키면 plan이 실패한다.
- **태그**: 수집기를 켠 EC2에는 `MetricsRole`(`redis` · `nginx` · `mongodb` · `postgres` · `pgbouncer`)과 `MetricsTargets`(예: `node:9100 redis:9121`, 켠 수집기의 `<이름>:<포트>`를 이름순 · 공백 구분)가 붙는다. Storage EC2도 같다. 수집기가 없으면 두 태그도 없다. 태그만 바뀌는 변경은 EC2를 교체하지 않는다.
- **보안 그룹**: `observability_images`로 모니터링을 켜면 모니터링 EC2에서 각 EC2의 `9100`과 본체 수집기 포트로 가는 규칙이 생긴다. 수집기를 켜지 않은 EC2에도 생긴다. 모니터링을 끄면 규칙이 없어 EC2 밖에서는 닿지 않는다. 대상을 찾는 방법은 [모니터링 호스트](docs/was-monitoring.md#수집-대상-탐색)에 있다.

## GitHub Actions 배포 준비

[AWS 인증과 환경별 승인 설정](docs/deployment.md)을 참고한다. `deploy.yml`은 정적 키 secret으로 인증한다. 기본값에서는 bootstrap이 인증용 리소스를 생성하지 않는다.

## 검증

PR 생성·업데이트 시 GitHub Actions의 `terraform / check`가 아래 검사를 실행한다. Terraform 1.9.8을 사용하며 최초 초기화에는 Provider 다운로드가 필요하다. `-backend=false`로 원격 상태 연결을 건너뛰고 `-lockfile=readonly`로 커밋한 Provider 버전을 유지한다.

`env/tests/`의 Network, Common, Compute, Storage, Container host, Redis, Nginx, PostgreSQL replica, Redis replica, MongoDB, MongoDB replica, WAS log store, Host exporters, Observability, Core 테스트는 `mock_provider "aws"`로 AWS 응답을 모의한다. AWS 로그인이나 리소스 생성 없이 배치와 설정을 검사할 수 있다. 실제 서비스의 통신과 상태는 배포 후 별도로 확인한다.

```powershell
terraform fmt -check -recursive
terraform -chdir=env init -backend=false -input=false -lockfile=readonly
terraform -chdir=env validate
terraform -chdir=bootstrap init -backend=false -input=false -lockfile=readonly
terraform -chdir=bootstrap validate
terraform -chdir=bootstrap test -no-color
terraform -chdir=env test -no-color
```

실패한 경우 Actions 로그의 테스트 파일명, `run` 이름과 실패한 조건을 확인한다. Compute만 실행할 때 Windows에서는 `terraform -chdir=env test -filter=tests\compute.tftest.hcl`, Linux에서는 `terraform -chdir=env test -filter=tests/compute.tftest.hcl`을 사용한다. 필터 경로가 다르면 0건으로 종료할 수 있으므로 통과 건수도 확인한다. 로컬에서 커밋 전 검사를 모두 실행하려면 `pre-commit run -a`를 사용한다.
