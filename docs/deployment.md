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

## 변경 계획과 적용

1. bootstrap 상태 저장소와 OIDC 역할을 먼저 준비한다. GitHub Actions 저장소 Variables에 `PROJECT_ACCOUNT`(12자리 문자열), `STATE_BUCKET`, `LOCK_TABLE`을 지정한다. Secret `TFVARS_JSON`에 검토한 환경 입력을 JSON 객체로 저장한다. 예제의 모든 환경 설정을 반영하고 `aws_account_id`, `region`은 반드시 명시한다. 운영 중인 설정을 일부 생략하면 기본값으로 되돌아갈 수 있다. 애플리케이션 비밀번호는 여기에 넣지 않는다.
2. main에 병합한 뒤 **Actions → Reviewed infrastructure → Run workflow**에서 main을 선택한다. 기본값은 plan 전용이다. 상태 버킷, 테이블과 AWS 역할은 자동으로 생성되지 않는다.
3. 적용 시에는 같은 화면에서 apply를 선택한다. plan 단계가 생성한 요약과 해당 커밋의 코드, 변수 변경을 다른 팀원이 검토한다. 요약은 리소스 주소와 작업 목록만 표시한다. 생성·삭제 이유를 판단하기 어렵다면 승인하지 말고 신뢰할 수 있는 로컬 환경에서 동일한 구성으로 상세 계획을 확인한다.
4. GitHub의 `aiops-apply` 환경 승인 후 적용 역할로 다시 계획한다. 시각 필드를 제외한 JSON 계획과 백엔드 설정의 SHA-256, main 커밋을 대조한다. 일치하는 경우에만 방금 만든 계획 파일을 적용한다. 차이가 있거나 승인 규칙이 누락되면 중단한다. 자동으로 재승인하지 않는다.
5. 실행 중인 작업은 취소하지 않고 직렬 처리한다. 실패 시 원격 상태와 실제 변경 사항을 먼저 확인하고 새 계획을 만든다. 이전 상태 파일을 덮어쓰지 않는다.

로컬에서 `python -B -m unittest discover -s scripts`로 AWS 연결 없이 배포 전 검사 로직을 실행한다.
