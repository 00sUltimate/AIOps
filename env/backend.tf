# 두 팀원이 같은 상태 경로를 쓰도록 경로와 암호화 설정을 공유한다.
# AWS 계정과 bootstrap 출력값은 env/backend.hcl에서 읽는다.
terraform {
  backend "s3" {
    key     = "aiops/terraform.tfstate"
    encrypt = true
  }
}
