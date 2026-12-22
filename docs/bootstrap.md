# Bootstrap 실행

`bootstrap/`은 env 배포 전에 상태 버킷, DynamoDB 잠금 테이블, 선택적인 GitHub OIDC 역할을 만든다. 자기 상태는 직접 만든 버킷의 `bootstrap/terraform.tfstate`에 두고 같은 테이블로 잠근다. env 상태(`aiops/terraform.tfstate`)와 경로가 달라 OIDC 역할을 쓰는 경우 env 역할은 bootstrap 상태 객체를 읽거나 쓰지 못한다. 잠금 테이블은 env와 함께 쓰므로 env 역할도 그 테이블의 잠금 항목은 읽고 쓸 수 있다.

GitHub Actions의 **Bootstrap state** 워크플로(`.github/workflows/bootstrap.yml`)를 main에서 수동으로 실행한다. 로직은 `scripts/bootstrap.py`에 있다. push, PR, 예약 실행은 없고, main이 아닌 ref나 다른 저장소에서는 작업이 실행되지 않는다. env 배포(`deploy.yml`)와 같은 동시 실행 그룹을 사용하므로 두 워크플로는 차례로 실행된다.

## 기존 리소스 사전 점검

상태 저장소가 이미 있는지 모르면 먼저 `PROJECT_ACCOUNT`와 아래의 `aiops-bootstrap` 승인 규칙, AWS 키를 설정한다. **Actions → AWS deployment preflight → Run workflow**에서 main을 선택한다. 승인 후 계정이 일치할 때만 서울 리전과 전역 서비스의 메타데이터를 조회한다. Terraform은 실행하지 않는다.

- S3는 이름에 `aiops` 또는 `tfstate`가 있는 버킷을 최대 10개까지 검사한다. 두 상태 파일의 존재 여부만 확인한다. DynamoDB는 기본 잠금 테이블과 이름에 프로젝트 또는 상태 키워드 및 `lock`이 있는 테이블을 확인한다.
- 기본 이름의 OIDC 역할과 IAM 정책, WAS 시크릿 메타데이터, 릴리스 이미지 다이제스트, `was-` 접두사의 ALB, 발급된 ACM 인증서, 퍼블릭 호스팅 영역을 확인한다. 공개 로그에는 조회 결과의 이름이나 ARN을 출력하지 않는다.
- `unknown`은 권한 부족 등으로 판별하지 못한 항목이다. 성공 표시는 조회 절차가 끝났다는 뜻이다. 이름 규칙이 다른 리소스나 다른 계정의 영역은 누락될 수 있으므로 결과만 보고 새 상태 저장소를 만들지 않는다.

## 준비

### GitHub 설정

| 종류 | 이름 | 값 |
| --- | --- | --- |
| Environment | `aiops-bootstrap` | 배포 가능 브랜치를 `main`으로 제한하고 태그를 허용하지 않는다. 다른 팀원의 필수 승인과 자기 승인 금지를 설정한다. 승인이 plan과 apply 모두의 실행 조건이 된다. `apply`를 켠 실행은 AWS를 호출하기 전에 이 두 설정을 GitHub API로 확인하고, 없으면 중단한다. |
| Variables | `PROJECT_ACCOUNT` | 프로젝트 AWS 계정 ID(12자리) |
| Variables | `STATE_BUCKET` | 만들 상태 버킷 이름. 전역에서 고유해야 한다. |
| Variables | `LOCK_TABLE` | 만들 잠금 테이블 이름(예: `aiops-tfstate-lock`) |
| Environment secret | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | 아래 권한을 가진 IAM 사용자의 액세스 키 |
| Environment secret | `BOOTSTRAP_TFVARS_JSON` | bootstrap 입력 JSON 객체. 최소 `{}` |

Variables 세 개는 env 배포(`docs/deployment.md`)도 그대로 읽는다. bootstrap이 만드는 버킷·테이블과 env가 쓰는 버킷·테이블이 같은 값에서 나온다. 리전은 `ap-northeast-2`로 고정한다.

`BOOTSTRAP_TFVARS_JSON`에는 `tags`, `github_actions`, 그리고 `region`, `state_bucket_name`, `lock_table_name`만 넣을 수 있다. 그 밖의 키는 거부한다. 뒤의 세 값은 Variables에서 채우므로 생략한다. 적더라도 Variables와 다르면 실행이 실패한다. `tags`의 값은 문자열이어야 한다. `github_actions`에는 `bootstrap/variables.tf`의 속성(`account_id`, `plan_policy_arn`, `apply_policy_arn`, `create_provider`, `immutable_subject`)만 넣을 수 있고, 오타 등 모르는 속성은 Terraform이 조용히 버리므로 실행 전에 거부한다. `github_actions.account_id`는 `PROJECT_ACCOUNT`와 같아야 한다.

```json
{
  "tags": {"Project": "aiops", "ManagedBy": "terraform", "Component": "tfstate"},
  "github_actions": {
    "account_id": "123456789012",
    "plan_policy_arn": "arn:aws:iam::123456789012:policy/aiops-read",
    "apply_policy_arn": "arn:aws:iam::123456789012:policy/aiops-provision",
    "create_provider": false
  }
}
```

`github_actions`는 선택 사항이며 현재 `deploy.yml`은 쓰지 않는다([AWS 인증과 승인](deployment.md)). 사용하려면 환경 보호 조건을 갖춘 뒤에 추가한다. 처음에는 생략해 상태 저장소만 만들 수 있다.

### 액세스 키 권한

키는 프로젝트 계정의 전용 IAM 사용자로 발급한다. 아래는 bootstrap 몫의 범위이고, env 배포 몫을 합친 전체 범위는 [배포 문서](deployment.md)를 따른다. 리소스는 가능한 한 `STATE_BUCKET`, `LOCK_TABLE`, `aiops-terraform-*` 역할로 좁힌다.

| 서비스 | 범위 |
| --- | --- |
| S3 | 상태 버킷의 생성·조회, 버전 관리·암호화·공개 차단·버킷 정책·태그 설정, `bootstrap/` 아래 객체의 읽기·쓰기 |
| DynamoDB | 잠금 테이블의 생성·조회·태그 설정, 잠금 항목의 읽기·쓰기·삭제 |
| IAM | `github_actions`를 쓸 때만: GitHub OIDC 공급자 조회(또는 생성), `aiops-terraform-*` 역할 생성·조회와 정책 연결·인라인 정책 설정. `tags`도 함께 쓰면 `iam:TagRole`, `iam:TagOpenIDConnectProvider`가 필요하다. |
| STS | `GetCallerIdentity`(계정 확인) |

`iam:AttachRolePolicy`는 `iam:PolicyARN` 조건으로 `arn:aws:iam::<계정>:policy/aiops-*`에만 허용한다. 이 키는 역할을 만들 수 있으므로 조건이 없으면 키가 유출됐을 때 `AdministratorAccess` 같은 임의의 관리형 정책을 역할에 붙여 권한을 넓힐 수 있다.

## 처음 실행하는 순서

1. 위의 environment, Variables, secret을 설정한다. `aiops-bootstrap`의 필수 승인과 자기 승인 금지가 빠지면 3의 `apply` 실행이 `Configure required reviewers and prevent self-review on aiops-bootstrap.`로 중단된다.
2. **Actions → Bootstrap state → Run workflow**에서 main을 선택하고 `apply`를 끈 채 실행한다. 로그의 `Bootstrap state: first`와 생성할 리소스 주소·작업 목록을 검토한다. 이 실행은 아무것도 만들지 않는다.
3. 같은 화면에서 `apply`를 켜고 다시 실행한다. 다른 팀원이 environment 승인을 하면 시작된다. 로컬 상태로 리소스를 만든 뒤 상태를 버킷의 `bootstrap/terraform.tfstate`로 옮기고, 옮긴 상태로 다시 계획해 변경이 없는지 확인한다. 로그의 `State migrated to s3://...`를 확인한다.
4. [인프라 배포 준비](deployment.md)에 따라 env 배포를 설정한다. `github_actions`를 나중에 추가했다면 `apply`를 끄고 계획을 확인한 뒤 켜고 적용한다.
5. 아래 "정적 키 보관과 교체"에 따라 키를 보관한다. 키는 회수하지 않는다.

이후 실행은 `Bootstrap state: remote`로 시작한다. S3 backend와 DynamoDB 잠금으로 초기화하고 계획을 만든 다음 `apply`가 켜진 경우 같은 계획 파일을 적용한다.

## 상태 판별

| 상태 버킷 | `bootstrap/terraform.tfstate` | 동작 |
| --- | --- | --- |
| 없음(404) | — | `first`: 로컬 backend로 계획하고, `apply`일 때 적용 후 버킷으로 이전 |
| 있음 | 있음 | `remote`: 원격 상태로 계획·적용 |
| 있음 | 없음 | 실패. 새로 만들 계획을 세우지 않는다. 아래 복구 절차를 따른다. |
| 403 등 그 밖의 응답 | — | 실패. 다른 계정의 버킷이거나 권한이 없다. 이름이나 키 권한을 확인한다. |

버킷 조회에는 `PROJECT_ACCOUNT`를 소유자로 지정하므로 다른 계정이 가진 같은 이름의 버킷은 403으로 실패한다.

## 실패 시 복구

`first`에서 적용이 시작된 뒤에는 적용이 일부만 끝나고 실패해도 runner의 로컬 상태를 먼저 보존한다. 저장소가 public이므로 상태 파일을 artifact로 올리거나 로그에 출력하지 않는다.

1. 버킷으로 이전을 세 번 시도한다. 성공하면 로그에 `State migrated to s3://<버킷>/bootstrap/terraform.tfstate`가 남는다. 작업은 실패로 끝나지만 다음 실행은 `remote`로 이어지므로 `apply`를 끄고 계획을 확인한 뒤 다시 적용한다.
2. 이전이 모두 실패하면 상태를 `s3://<버킷>/bootstrap/recovery/<실행 ID>.tfstate`에 올리고 그 위치를 로그에 남긴다(`Local state saved to ...`). 다음 실행은 "버킷은 있고 상태가 없음"으로 실패한다. 먼저 콘솔에서 `LOCK_TABLE` 테이블이 있는지 확인한다. 없으면 아래 3을 따른다. 있으면 키 권한을 가진 담당자가 복구용 상태를 확인하고 정식 경로로 복사한다. 그 뒤 `apply`를 끄고 실행해 `remote` 계획을 확인한다.

   ```powershell
   aws s3 cp "s3://<버킷>/bootstrap/recovery/<실행 ID>.tfstate" "s3://<버킷>/bootstrap/terraform.tfstate" --sse AES256
   ```

3. **버킷은 생겼고 잠금 테이블은 없는 경우.** 이전은 대상 backend의 잠금을 잡아야 하므로 이 상태에서는 세 번 모두 실패한다. 로그의 `State migration attempt N failed` 앞에 Terraform의 state lock 획득 오류(DynamoDB `ResourceNotFoundException`)가 보이고, 콘솔에는 버킷만 있고 `LOCK_TABLE` 테이블이 없다. 복구용 상태를 정식 경로로 복사해도 `remote` 계획이 없는 테이블에 잠금을 잡지 못해 막힌다. 첫 적용이라 지킬 데이터가 없으므로 다음 순서로 처음부터 다시 실행한다.
   1. 버킷의 모든 객체 버전과 삭제 마커(복구용 키 포함)를 지워 버킷을 비운다. 버전 관리가 켜져 있으므로 콘솔의 "비우기"나 버전 표시 상태에서 삭제한다.
   2. 버킷과 로그·콘솔에서 확인한 그 밖의 부분 생성 리소스(예: OIDC 역할)를 삭제한다.
   3. `apply`를 끄고 실행해 `Bootstrap state: first`를 확인한 뒤 `apply`로 다시 실행한다.
4. **복구용 상태를 올리지 못한 경우.** put-object가 실패하면 원인과 관계없이 상태에 들어 있던 리소스 주소를 로그에 남긴다(예: `aws_dynamodb_table.lock`, `aws_iam_role.github["plan"]`). 주소에는 `count`·`for_each` 키가 포함되어 `terraform import`에 그대로 쓸 수 있다.
   - 버킷이 없으면 다음 실행은 다시 `first`가 된다. 목록의 리소스가 데이터가 없는 새 리소스이면 삭제하고 처음부터 다시 실행한다. 삭제할 수 없으면 로컬에서 `bootstrap/backend_override.tf`로 local backend를 지정하고 `terraform import`로 로컬 상태를 만든 뒤, 같은 로컬 상태로 `apply`해 버킷과 테이블을 만들고 override를 지워 `terraform -chdir=bootstrap init -migrate-state -backend-config=../env/backend.hcl`로 버킷에 옮긴다.
   - 버킷은 있는데 권한·버킷 정책 등으로 업로드가 실패했다면 다음 실행은 "버킷은 있고 상태가 없음"으로 실패한다. 테이블이 없으면 3을 따른다. 테이블도 있으면 키 권한을 고친 뒤 로컬에서 local backend로 목록의 리소스를 모두 `terraform import`하고, 위와 같이 `-migrate-state`로 버킷의 `bootstrap/terraform.tfstate`에 옮긴다. 그 뒤 `apply`를 끄고 실행해 `remote` 계획을 확인한다.
5. `Plan after state migration is not empty.`로 실패하면 상태는 이미 버킷에 있다. `apply`를 끄고 계획을 다시 실행해 차이를 확인한다.

GitHub의 작업 시간 제한이나 runner 강제 종료처럼 프로세스가 바로 끝나는 경우에는 이 보존 단계가 실행되지 않는다. 이 경우 위 4와 같이 리소스를 확인한다.

## 정적 키 보관과 교체

bootstrap과 env 배포(`deploy.yml`)는 IAM 사용자 하나의 정적 키를 쓴다. 키를 둘 위치와 교체 절차는 [배포 문서](deployment.md)에서 정한다. OIDC 역할로 바꾸면 이 키를 비활성화하고 삭제한다.

## 로컬에서 확인할 때

원격 상태를 확인할 때는 `env/backend.hcl`의 같은 값으로 초기화한다. 상태 경로는 `bootstrap/backend.tf`의 `key`가 정한다. `bootstrap/terraform.tfvars`에는 Variables와 `BOOTSTRAP_TFVARS_JSON`과 같은 값을 적는다. 적용은 워크플로에서 한다.

```powershell
terraform -chdir=bootstrap init -backend-config=../env/backend.hcl
terraform -chdir=bootstrap plan -lock-timeout=30s
```

로컬에서 `python -B -m unittest discover -s scripts`로 AWS 연결 없이 상태 판별과 보존 로직을 실행한다.
