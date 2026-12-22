# bootstrap 이 만든 버킷에 자기 상태를 둔다. env 와 다른 경로를 써서 env 역할이 읽지 못하게 한다.
# 버킷 · 리전 · 잠금 테이블 · 계정은 -backend-config 로 받는다 (docs/bootstrap.md).
terraform {
  backend "s3" {
    key     = "bootstrap/terraform.tfstate"
    encrypt = true
  }
}
