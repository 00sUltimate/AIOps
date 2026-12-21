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


## WAS 릴리스

백엔드 담당자는 빌드에 성공한 `tripadvisor/was-api`의 전체 커밋 태그와 ECR 다이제스트를 전달한다. OCI 인덱스의 경우 태그에 연결된 최상위 다이제스트를 사용한다. AIOps에서는 Terraform만 태스크 정의와 서비스 버전을 갱신한다.

1. 팀의 `TFVARS_JSON`에는 `existing_ecr_repository_name = "tripadvisor/was-api"`, 포트 8080, 경로 `/healthz`, `app_image_tag = null`에 해당하는 JSON 값을 넣는다. `was_release`는 이 파일에 덮어쓰지 않는다.
2. 기본 릴리스는 비어 있다. 실제 DB와 JWT 시크릿 주입 및 태스크 시작에 필요한 메모리를 검증하기 전에는 활성화하지 않는다. 권한이 있는 담당자는 다음 명령으로 태그를 검증한다.

```powershell
aws ecr describe-images --region ap-northeast-2 --repository-name tripadvisor/was-api --image-ids "imageTag=$tag" --query 'imageDetails[0].imageDigest' --output text
```

3. `env/was-release.auto.tfvars.json`의 `was_release`를 `{"tag":"<전체 커밋 SHA>","digest":"sha256:<64자리 해시>"}` 객체로 바꿔 PR을 올린다. 이 파일은 로컬 Terraform도 자동으로 읽는다. DB·시크릿 준비 후 최초 서비스 생성은 수동 계획과 팀원 승인으로 진행한다.
4. 첫 배포가 안정화된 뒤 저장소 변수 `WAS_CD_ENABLED=true`를 켜면 이 파일이 main에서 바뀔 때만 릴리스 계획이 자동 실행된다. 승인 전후 모두 ECS 태스크 정의 교체와 서비스 업데이트만 허용한다. 다른 인프라 변경이 섞이면 별도 수동 계획으로 검토한다. 자동 실행에도 팀원 승인이 필요하다.
5. 이전 태스크 정의는 복구를 위해 남긴다. 롤백 보존 기간을 정한 후 미사용 리비전과 이미지 정리는 별도로 진행한다. 이전에 사용한 태그를 덮어쓰지 않는다.


## DockerSource 릴리스

DockerSource의 `CD ECR`은 PostgreSQL, PgBouncer, Redis, MongoDB, Nginx, Prometheus, Alertmanager, Grafana를 빌드해 같은 계정의 `dockersource/<이미지>`에 게시한다. exporter는 DockerSource가 참조하는 별도 이미지다.

1. ECR 저장소가 없다면 `dockersource_release`를 `null`로 두고 `TFVARS_JSON`에서 `dockersource_manage_repositories`를 `true`로 설정한다. `Reviewed infrastructure`를 main에서 수동 실행해 계획을 확인하고 승인 후 적용한다. 이미 만든 저장소를 그대로 사용하려면 이 값을 `false`로 둔다. Terraform에 편입하는 경우 먼저 기존 `dockersource/<이미지>`를 `module.dockersource.aws_ecr_repository.image["<이미지>"]`로 가져온다.
2. DockerSource의 `CD ECR`을 실행하고 `dockersource-terraform-release` 아티팩트의 `dockersource-release.auto.tfvars.json`을 AIOps의 `env/`에 반영한다. 저장소 간 자동 푸시 없이 릴리스와 커밋을 함께 검토한다. `TFVARS_JSON`에는 `dockersource_release`를 넣지 않는다.
3. `TFVARS_JSON`의 `dockersource_targets`에 이미 준비된 Linux EC2와 Compose 프로젝트를 지정한다. `services`는 호스트의 Compose 서비스 이름을 DockerSource 이미지 이름에 매핑한다. 아래는 모니터링 호스트 한 대의 예시다.

```json
{
  "dockersource_targets": {
    "monitoring": {
      "instance_id": "i-0123456789abcdef0",
      "project_name": "aiops-monitoring",
      "compose_file": "/opt/aiops-monitoring/compose.yaml",
      "services": {
        "prometheus": "prometheus",
        "alertmanager": "alertmanager",
        "grafana": "grafana"
      }
    }
  }
}
```

호스트에는 SSM Agent, AWS CLI, 시스템 전역 Docker Compose 플러그인과 `flock`이 필요하다. Compose 파일에는 서비스의 네트워크, 볼륨, 헬스체크와 의존성이 정의돼 있어야 한다. `.env`와 시크릿 파일은 호스트에서 관리한다. 데이터 호스트의 볼륨 마운트, MongoDB 복제 세트 초기화와 exporter 준비는 각 서비스의 기존 운영 절차를 따른다. Alertmanager를 배포할 때는 실제 웹훅 주소와 토큰이 필요하다.

호스트 역할에는 SSM 관리 권한, ECR 인증과 대상 저장소의 다운로드 권한을 부여한다. 사설 호스트에는 SSM 및 ECR API·Registry와 ECR 레이어용 S3에 도달하는 경로가 필요하다. 인터넷 경로가 없는 데이터 서브넷은 해당 VPC 엔드포인트를 먼저 준비한다. Terraform plan 역할은 ECR 이미지와 SSM 구성을 조회할 수 있어야 하며, apply 역할은 대상 계정·문서·인스턴스에 한정된 SSM Document 및 Association 관리 권한이 필요하다. 저장소까지 Terraform이 맡는 경우 ECR 저장소 관리 권한을 추가한다.

4. 릴리스가 main에 반영되면 `Reviewed infrastructure`를 수동 실행한다. 첫 실행은 plan만 보고, 적용할 때는 `apply`를 선택해 `aiops-apply` 환경 승인을 거친다. Terraform은 ECR의 커밋 태그가 manifest의 다이제스트와 일치하는지 확인한 뒤, 지정된 서비스만 다이제스트로 내려받아 시작한다. SSM 실행과 Docker Compose 준비 상태 확인이 실패하면 적용을 실패 처리한다. 성공한 이미지 덮어쓰기 파일은 호스트의 `compose.dockersource-<project_name>.release.json`에 남는다.

실패하면 대상 SSM Association 실행 기록과 컨테이너 상태를 확인한다. 되돌릴 때는 이전에 검증된 manifest를 복원해 같은 승인 절차로 다시 적용한다. 이미지 롤백은 데이터 볼륨의 내용을 복원하지 않는다.

## 배포 후 확인과 복구

Terraform 적용이 성공하면 `scripts/verify.py`에서 현재 서비스의 PRIMARY 배포가 완료됐는지, 실행 중인 태스크 수와 리비전이 기대값과 일치하는지 검사한다. ALB에는 상태 검사 경로로 최대 6회 요청하며, 요청당 8초의 제한과 재시도 간격 5초를 둔다. HTTP 200만 통과한다. WAS를 비활성화한 인프라 전용 실행에서는 생략한다.

- **ECS 배포 도중 실패** 시 기존 배포 회로 차단기가 직전 완료 버전으로 복구를 시도한다. 최초 배포에는 돌아갈 완료 버전이 없을 수 있다. ECS 서비스 이벤트, 중지된 태스크 사유와 대상 그룹 상태를 확인한다. 이전 버전이 정상 응답해도 목표 리비전과 다르면 검사를 실패시킨다.
- **배포 완료 후 HTTP 검사 실패** 시 워크플로는 실패로 끝난다. 이 검사만으로 자동 복구가 실행되지는 않는다. ALB, 상태 검사 경로, DB 의존성, 모니터링을 확인한다.
- **이전 버전 복원** 시 일단 `WAS_CD_ENABLED`를 끈다. 정상 작동했던 태그와 다이제스트가 ECR에 남아 있는지 확인하고 그 두 값을 복원하는 PR을 만든다. 첫 릴리스를 단순 취소해 null로 만들면 런타임을 제거하는 계획이 될 수 있다. 병합 후 수동 실행에서 계획을 확인하고 팀원의 승인을 받는다. 복구된 버전의 상태와 Grafana의 응답 기록을 확인한 뒤 자동 실행을 재개한다.

배포 시나리오를 실제 AWS에서 검증할 때는 테스트용 환경에서 정상 릴리스, 의도한 상태 검사 실패, 이전 버전 복구, Git과 실제 배포 버전 일치 순서로 결과를 남긴다.
