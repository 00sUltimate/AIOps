# 인프라 배포 준비

## GitHub OIDC와 승인

OIDC를 사용하면 실행 중인 GitHub 작업이 저장소와 환경을 증명하고 AWS에서 일시적으로 역할을 빌린다. 개인 CSV나 백엔드 키를 이 저장소의 Secrets에 복사하지 않는다. PR 검사는 이 역할을 사용하지 않는다.

1. AIOps의 Settings → Environments에서 `aiops-plan`, `aiops-apply`를 만든다. **두 환경 모두** 배포 가능 브랜치를 `main`으로 제한하고 태그를 허용하지 않는다. apply에는 다른 팀원의 필수 승인, 자기 승인 금지, 관리자 우회 금지를 설정한다. main에도 PR 리뷰와 CI 성공을 요구한다. 이 보호가 없으면 환경 이름만으로 브랜치를 보장할 수 없으므로 역할을 활성화하지 않는다.
2. 조직의 [OIDC subject 형식](https://docs.github.com/en/actions/reference/security/oidc)을 확인한다. 기본 설정은 GitHub의 소유자·저장소 숫자 ID를 포함한다. 기존 이름 기반 형식인 경우에만 `immutable_subject = false`를 사용한다. 신뢰 대상에 와일드카드는 허용하지 않는다.
3. AWS 관리자가 인프라 조회용과 적용용 고객 관리 정책을 각각 검토해 준비한다. 조회 정책은 Terraform이 읽는 EC2, ELB, ECS, ECR, Auto Scaling, IAM 리소스와 공개 SSM AMI 경로 조회에 한정한다. 적용 정책은 관리할 리소스의 변경과 지정한 EC2 역할의 PassRole 등 필요한 권한만 부여한다. CI 역할 자체의 변경, 조직 관리, 임의 정책 연결, 상태 버킷 변경 권한은 포함하지 않는다. 이 정책은 계정별 검토가 필요하므로 자동 생성하지 않는다.
4. 실제 계정 번호와 정책 ARN을 로컬 `bootstrap/terraform.tfvars`에 설정한다. 기존 공급자가 있으면 재사용한다. IAM의 GitHub 공급자가 없을 때만 `create_provider = true`로 둔다.

```hcl
github_actions = {
  account_id       = "123456789012"
  plan_policy_arn  = "arn:aws:iam::123456789012:policy/aiops-read"
  apply_policy_arn = "arn:aws:iam::123456789012:policy/aiops-provision"
  create_provider  = false
}
```

5. 기존 bootstrap 상태를 가진 담당자 한 명이 계획을 검토한 뒤 적용한다. `terraform -chdir=bootstrap output github_role_arns`로 환경별 역할 ARN을 확인한다. 원격 상태의 `aiops/terraform.tfstate` 객체는 plan에서 읽기, apply에서 읽기·쓰기를 허용한다. 두 역할은 버킷 목록 조회와 지정 테이블의 잠금 처리를 할 수 있다. 첨부하는 추가 정책이 이 범위를 넓히지 않는지 확인한다.

기본값 `github_actions = null`은 최초 적용 시 IAM 리소스를 만들지 않는다. 이미 사용 중인 구성을 제거할 때는 워크플로를 중지하고 공급자를 공유하는 다른 역할이 있는지 먼저 확인한다.
