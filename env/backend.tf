# 부분 설정: 값은 코드에 두지 않고 -backend-config 로 주입한다.
#   cd env; cp backend.hcl.example backend.hcl   # bootstrap 출력값으로 수정
#   terraform init -backend-config=backend.hcl
terraform {
  backend "s3" {}
}
