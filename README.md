# AIOps

00sUltimate AIOps 인프라 저장소. AWS 위에 Terraform 으로 인프라를 구성한다.

## 구조

```
bootstrap/            state 용 S3 버킷 + DynamoDB lock 테이블 (로컬 state, 최초 1회)
backend.tf            루트 모듈의 S3 backend 부분 설정
backend.hcl.example   backend 값 예시
main.tf ...           루트 모듈 (단일, 환경 디렉토리 · workspace 없음)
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
2. 루트 모듈
   ```
   cp backend.hcl.example backend.hcl        # 값을 bootstrap 출력으로 수정
   cp terraform.tfvars.example terraform.tfvars
   terraform init -backend-config=backend.hcl
   terraform plan
   ```

`backend.hcl` · `terraform.tfvars` 는 git 에 올리지 않는다.

## 검증

```
terraform fmt -check -recursive
terraform init -backend=false && terraform validate
pre-commit run -a
```
