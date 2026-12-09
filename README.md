# AIOps

00sUltimate AIOps 인프라 저장소. AWS 위에 Terraform 으로 인프라를 구성한다.

## 구조

```
bootstrap/            state 용 S3 버킷 + DynamoDB lock 테이블 (로컬 state, 최초 1회)
env/                  배포 시 실행하는 루트 모듈 + 배포 값 예시 (backend.hcl · tfvars)
                      환경 분리 (dev/prod) 없음 — env/ 는 하나뿐, workspace 도 없다
modules/common        공용 Security Group · IAM role/policy
modules/network       VPC · subnet · NAT
modules/compute       EKS/EC2(GPU) 노드
modules/storage       S3 · EFS (모델 · 데이터)
modules/observability Prometheus · Grafana
```

모듈은 현재 골격만 있고 리소스는 없다.

## 사용법

Terraform 버전은 `.terraform-version` 을 따른다.

1. bootstrap (최초 1회, 로컬 state)
   ```
   cd bootstrap
   terraform init
   terraform apply -var state_bucket_name=<전역 유일한 버킷 이름>
   ```
   출력된 버킷 · lock 테이블 이름을 확인한다.
2. 루트 모듈 (`env/`)
   ```
   cd env
   cp backend.hcl.example backend.hcl        # 값을 bootstrap 출력으로 수정
   cp terraform.tfvars.example terraform.tfvars
   terraform init -backend-config=backend.hcl
   terraform plan
   ```

`backend.hcl` · `terraform.tfvars` 는 git 에 올리지 않는다.

## 검증

```
terraform fmt -check -recursive          # 저장소 루트에서
(cd env && terraform init -backend=false && terraform validate)
(cd bootstrap && terraform init -backend=false && terraform validate)
pre-commit run -a
```
