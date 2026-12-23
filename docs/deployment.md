# 인프라 배포 준비

## AWS 인증과 승인

`deploy.yml`은 IAM 사용자 하나의 정적 액세스 키로 AWS에 인증한다. plan과 apply 작업이 같은 키를 쓰므로 두 단계의 AWS 권한은 같다. 이전의 "plan은 읽기 전용 역할" 분리는 없고, plan 단계도 apply와 같은 변경 권한을 가진다. 두 작업은 GitHub 환경이 다를 뿐이며, `aiops-apply`에는 승인 단계를 두지 않는다. PR 검사는 이 키를 사용하지 않는다.

필요한 값은 다음과 같다.

| 종류 | 이름 | 용도 |
| --- | --- | --- |
| Secret | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | 배포용 IAM 사용자의 정적 키 |
| Secret | `TFVARS_JSON` | 검토한 환경 입력 |
| Variable | `PROJECT_ACCOUNT`, `STATE_BUCKET`, `LOCK_TABLE` | 배포 계정, 상태 버킷, 잠금 테이블 |
| Environment | `aiops-plan`, `aiops-apply` | 각각 plan, apply 작업이 사용 |

키는 **환경 secret**으로 `aiops-plan`과 `aiops-apply`에 각각 등록한다. 그러면 환경의 브랜치 규칙을 통과한 작업만 키를 읽는다. 저장소 수준 secret에 두면 다음이 가능해진다.

- 환경을 지정하지 않은 작업도 키를 쓴다.
- 저장소 쓰기 권한자가 같은 저장소 브랜치의 PR에서 워크플로를 고쳐 키를 읽을 수 있다.

개인 CSV나 개인 사용자 키는 Secrets에 복사하지 않는다. 이 배포 전용 IAM 사용자의 키만 쓴다. `role-session-name`이 없어졌으므로 CloudTrail에서 plan과 apply, 실행 단위가 모두 같은 IAM 사용자로 기록된다. 실행 구분은 GitHub Actions 실행 기록으로 한다.

### 키의 권한 범위

같은 IAM 사용자의 키가 bootstrap 몫과 env 몫을 함께 가진다. 정책 원본은 저장소 밖에서 관리하고 이 문서는 범위만 말한다.

- bootstrap 몫: 상태 버킷의 설정과 정책, `bootstrap/` 아래 상태 객체, 잠금 테이블, `aiops-*` 역할 관리와 `aiops-*` 정책의 조건부 연결, OIDC 공급자. 세부는 [bootstrap 문서](bootstrap.md)의 권한 표.
- env 몫: EC2, ELB, Auto Scaling, ECS, ECR, Route 53, 로그 등 관리 대상 리소스의 변경과 `aiops/terraform.tfstate`의 읽기·쓰기.

따라서 plan 작업도 이 전체 권한을 쓴다. env 배포 키가 bootstrap 상태 객체도 읽고 쓸 수 있다. 정적 키를 쓰는 동안 plan 단계의 읽기 전용 분리는 없다.

1. AIOps의 Settings → Environments에서 `aiops-plan`, `aiops-apply`를 만든다. **두 환경 모두** 배포 가능 브랜치를 `main`으로 제한하고 태그를 허용하지 않는다. `aiops-apply`에는 필수 승인자를 설정하지 않아도 되며, apply를 선택해 실행하면 plan 뒤에 바로 적용한다. main에도 PR 리뷰와 CI 성공을 요구한다. 이 보호가 없으면 환경 이름만으로 브랜치를 보장할 수 없으므로 키를 등록하지 않는다.
2. AWS 관리자가 배포용 IAM 사용자와 정책을 검토해 준비한다. plan이 변경 권한을 함께 가지므로 정책은 관리할 리소스의 변경과 지정한 EC2 역할의 PassRole 등 필요한 권한으로 한정하고, 조직 관리 권한은 포함하지 않는다. 정책 연결은 `aiops-*` 이름의 정책이나 지정한 AWS 관리형 정책으로 조건을 건 경우만 허용한다. 이 정책은 계정별 검토가 필요하므로 자동 생성하지 않는다.
3. 키를 위 환경 secret에 등록한다. 주기적으로 교체하며 키가 등록된 모든 곳(`aiops-bootstrap`, `aiops-plan`, `aiops-apply`, 저장소 수준에 뒀다면 그곳도)을 함께 바꾼다. 유출이 의심되면 IAM에서 즉시 키를 비활성화한다.

bootstrap의 `github_actions` 입력으로 만드는 GitHub OIDC 역할(`aiops-terraform-plan`, `aiops-terraform-apply`)은 선택 사항이며 현재 `deploy.yml`은 쓰지 않는다. 상태 버킷과 잠금 테이블이 이미 있으면 bootstrap 워크플로 없이도 env 배포가 가능하다. 기본값 `github_actions = null`은 IAM 리소스를 만들지 않는다. 이미 만든 OIDC 구성을 나중에 제거할 때는 워크플로를 중지하고 공급자를 공유하는 다른 역할이 있는지 먼저 확인한다.

### Storage 선행 조건

`storage_images`를 지정하기 전에 아래를 준비한다. 정책 원본은 저장소 밖에 있으므로 AWS 관리자가 추가한다.

- 서울 리전 ECR의 `tripadvisor/postgres`, `tripadvisor/pgbouncer` 저장소에 DockerSource 이미지를 게시하고 그 다이제스트를 입력한다.
- 배포 키: Storage EC2 역할(`aiops-storage-*`)의 `iam:PassRole`, 두 저장소의 `ecr:DescribeRepositories`, `ecr:DescribeImages`(plan의 이미지 확인), 준비 게이트의 `ec2:GetConsoleOutput`. 역할 · 인라인 정책 · 인스턴스 프로필 관리는 기존 `aiops-*` 역할 권한 범위에 든다.
- WAS 시크릿에 `DB_USERNAME`, `DB_PASSWORD`가 있어야 한다(아래 WAS 릴리스 표).
- **적용 전에** Secrets Manager의 `aiops/data` JSON 시크릿(다른 이름은 `data_secret_name`, Redis와 같은 시크릿)에 `PG_REPLICATION_PASSWORD`와 `PG_MONITOR_PASSWORD`를 비어 있지 않은 문자열로 넣는다(줄바꿈 금지). 없으면 DB 호스트가 `FAIL secret`으로 멈추고 뜨지 않는다. Redis를 켜지 않아도 필요하다. 배포 키에는 이 시크릿의 `secretsmanager:DescribeSecret`이 필요하다.
- 이 두 키를 도입한 버전을 이미 운영 중인 Storage에 처음 적용하면 user data가 바뀌어 두 Storage EC2가 교체된다. 데이터 볼륨은 유지되고 기존 `replicator` · `pgmonitor` 계정의 비밀번호는 부팅 때 시크릿 값으로 바뀐다. 교체되는 동안 DB가 중단되므로 적용 시점을 정해 둔다.
- 지표 수집기를 띄우려면 `TFVARS_JSON`의 `storage_exporter_images`에 `node`, `postgres`, `pgbouncer` 다이제스트를 넣는다(값은 `env/terraform.tfvars.example`). 나중에 넣거나 바꿔도 해당 호스트가 교체되므로 위 교체와 함께 적용한다.
- 부팅이 실패해 준비 게이트가 `FAIL`로 끝나면 원인을 고친 뒤 `TFVARS_JSON`의 `storage_boot_generation`을 1 올려 다시 적용한다. 두 Storage EC2가 교체되고 데이터 볼륨은 유지된다. 같은 값으로 다시 적용하면 남아 있는 `FAIL` 줄 때문에 또 실패한다.
- Storage EC2는 Data 서브넷에서 NAT 인스턴스를 거쳐 80 · 443으로만 나간다. 컨테이너를 시작할 때마다 시크릿을 읽으므로 NAT가 멈추면 새 EC2의 부팅과 재부팅 · 컨테이너 재시작이 실패한다. 이미 실행 중인 컨테이너에는 영향이 없다.

### Redis 선행 조건

`redis_image_digest`를 지정하기 전에 아래를 준비한다. 정책 원본은 저장소 밖에 있으므로 AWS 관리자가 추가한다.

- 서울 리전 ECR의 `tripadvisor/redis` 저장소에 DockerSource 이미지를 게시하고 그 다이제스트를 `TFVARS_JSON`의 `redis_image_digest`에 넣는다.
- Secrets Manager의 `aiops/data` JSON 시크릿(다른 이름은 `data_secret_name`)에 `REDIS_PASSWORD`를, WAS 시크릿 `aiops/was`에도 같은 값의 `REDIS_PASSWORD`를 넣는다. 큰따옴표 · 역슬래시 · 줄바꿈은 쓰지 않는다(이미지가 기동을 거부한다). `${`도 쓰지 않는다(앱이 값을 Spring placeholder로 다시 해석할 수 있다). Redis를 켜면 WAS 태스크가 `REDIS_PASSWORD` 키를 요구하므로 키가 없으면 태스크가 뜨지 않는다.
- 배포 키: Redis EC2 역할(`aiops-host-*`)의 `iam:PassRole`(`ec2.amazonaws.com` 한정), `tripadvisor/redis`의 `ecr:DescribeRepositories` · `ecr:DescribeImages`, `aiops/data`의 `secretsmanager:DescribeSecret`. 역할 · 인라인 정책 · 인스턴스 프로필 관리와 준비 게이트의 `ec2:GetConsoleOutput`은 기존 범위에 든다.
- 부팅이 실패해 준비 게이트가 `FAIL`로 끝나면 원인을 고친 뒤 `TFVARS_JSON`의 `redis_boot_generation`을 1 올려 다시 적용한다. Redis EC2만 교체되고 캐시는 비어서 시작한다.

### MongoDB 선행 조건

`mongodb_image_digest`를 지정하기 전에 아래를 준비한다. 정책 원본은 저장소 밖에 있으므로 AWS 관리자가 추가한다.

- 서울 리전 ECR의 `tripadvisor/mongodb` 저장소에 DockerSource 이미지를 게시하고 그 다이제스트를 `TFVARS_JSON`의 `mongodb_image_digest`에 넣는다.
- Secrets Manager의 `aiops/data` JSON 시크릿(다른 이름은 `data_secret_name`)에 아래 키를 비어 있지 않은 문자열로 넣는다(줄바꿈 금지).

  | 키 | 값 |
  | --- | --- |
  | `MONGO_INITDB_ROOT_USERNAME` · `MONGO_INITDB_ROOT_PASSWORD` | 관리자 계정. 첫 초기화 때만 만들어진다. |
  | `MONGO_MONITOR_USER` · `MONGO_MONITOR_PASSWORD` | 지표 수집 계정. 사용자 이름이 관리자와 달라야 한다. |
  | `MONGO_CORE_USER` · `MONGO_CORE_PASSWORD` | 코어 전용 계정. 비밀번호를 접속 URI에 넣을 때는 percent-encoding이 필요하므로 영문자와 숫자만 쓰면 편하다. |
  | `MONGO_KEYFILE` | `openssl rand -base64 756 \| tr -d '\n'`의 출력 한 줄(base64 문자, 1024자 이하). 뒤에 붙을 멤버도 같은 값을 쓴다. |

- 배포 키: `tripadvisor/mongodb`의 `ecr:DescribeRepositories` · `ecr:DescribeImages`. `aiops-host-*` 역할의 `iam:PassRole`과 `aiops/data`의 `secretsmanager:DescribeSecret`은 Redis 때 추가한 범위에 든다. 데이터 볼륨의 생성 · 연결 · 삭제 스냅샷은 Storage가 쓰는 EBS 권한과 같다.
- 부팅이 실패해 준비 게이트가 `FAIL`로 끝나면 원인을 고친 뒤 `TFVARS_JSON`의 `mongodb_boot_generation`을 1 올려 다시 적용한다. MongoDB EC2만 교체되고 데이터 볼륨과 사설 IP는 유지된다.
- mongod는 떴는데 PRIMARY가 되지 않으면 `FAIL`이 아니라 준비 게이트의 15분 시간 초과로 끝난다. 준비 확인 한 번이 mongod 대기 약 120초와 PRIMARY 대기 약 60초까지 쓸 수 있고, 실패하면 다시 시도하기 때문이다. 복구 방법은 위와 같다.
- 부팅 로그에 `Authentication failed`가 남고 `FAIL ready`로 끝나면 시크릿의 관리자 비밀번호가 DB와 다른지 먼저 확인한다. **데이터가 없는 첫 부팅**이었다면 관리자 계정이 만들어지기 전에 초기화가 끊긴 볼륨일 수 있다. 증상은 같지만 `mongodb_boot_generation`을 올려도 낫지 않는다. 이때는 `mongodb_image_digest`를 null로 적용했다가 다시 켜서 빈 볼륨으로 시작한다(스냅샷이 하나 남는다). 데이터가 있는 볼륨에는 쓰지 않는다.

### 모니터링 선행 조건

`observability_images`를 지정하기 전에 아래를 준비한다. 정책 원본은 저장소 밖에 있으므로 AWS 관리자가 추가한다. 켜는 절차는 [모니터링 호스트](was-monitoring.md)에 있다.

- 서울 리전 ECR의 `tripadvisor/prometheus` · `tripadvisor/alertmanager` · `tripadvisor/grafana` 저장소에 DockerSource 이미지를 게시한다. Alertmanager를 띄우지 않아도 plan이 세 이미지를 모두 조회한다.
- 배포 키: 세 저장소의 `ecr:DescribeRepositories` · `ecr:DescribeImages`, 모니터링 EC2 역할(`aiops-monitoring-ssm`)의 `iam:PassRole`(`ec2.amazonaws.com` 한정)과 인라인 정책 관리(`iam:PutRolePolicy` · `iam:GetRolePolicy` · `iam:DeleteRolePolicy`), 네트워크 인터페이스의 생성 · 변경 · 삭제(MongoDB의 고정 주소와 같은 권한).
- Alertmanager를 띄우려면 웹훅 토큰이 든 JSON 시크릿과 배포 키의 그 시크릿 `secretsmanager:DescribeSecret`이 필요하다. 키의 값은 비어 있지 않은 문자열이고 공백 · 줄바꿈이 없어야 한다.

### 코어 선행 조건

`core_image_digest`를 지정하기 전에 아래를 준비한다. 정책 원본은 저장소 밖에 있으므로 AWS 관리자가 추가한다. 켜는 절차와 확인은 [코어](core.md)에 있다.

- 서울 리전 ECR의 `tripadvisor/infcore` 저장소에 AIOps-Agent 이미지를 게시하고 그 다이제스트를 `TFVARS_JSON`의 `core_image_digest`에 넣는다. `observability_images`와 `mongodb_image_digest`도 있어야 한다.
- Secrets Manager에 `aiops/core` JSON 시크릿(다른 이름은 `core_secret_name`)을 만들고 아래 키를 비어 있지 않은 문자열로 넣는다(줄바꿈과 `${` 금지). 키가 없으면 부팅이 `FAIL secret`으로 끝난다.

  | 키 | 값 |
  | --- | --- |
  | `AIOPS_CONSOLE_PASSWORD` | 콘솔 계정 `admin`의 비밀번호 |
  | `AIOPS_WEBHOOK_TOKEN` | Alertmanager와 코어가 함께 쓰는 토큰. 공백 금지. |
  | `MONGO_CORE_USER` · `MONGO_CORE_PASSWORD` | `aiops/data`의 같은 키와 같은 값. 접속 URI에 그대로 들어가므로 영문자와 숫자만 쓴다. |
  | `AIOPS_LLM_API_KEY` | `core_llm`을 지정할 때만 필요하다. |

- 배포 키: `tripadvisor/infcore`의 `ecr:DescribeRepositories` · `ecr:DescribeImages`, `aiops/core`의 `secretsmanager:DescribeSecret`. 코어 EC2 역할(`aiops-host-core`)의 `iam:PassRole`과 인라인 정책 관리, 네트워크 인터페이스, 준비 게이트의 `ec2:GetConsoleOutput`은 Redis · MongoDB 때의 범위에 든다.

### 운영 화면 공개 선행 조건

`public_consoles_enabled`를 켜기 전에 아래를 확인한다. 정책 원본은 저장소 밖에 있으므로 AWS 관리자가 추가한다. 주소와 주의점은 [운영 화면 공개](was-monitoring.md#운영-화면-공개)에 있다. 실제 AWS에서는 아직 확인하지 않았다.

- 배포 키: ECS 서비스와 달리 Terraform이 대상을 직접 등록하므로 `elasticloadbalancing:RegisterTargets` · `DeregisterTargets` · `DescribeTargetHealth`가 필요하다. Route 53 변경 권한을 레코드 이름으로 좁혔다면 `grafana` · `prometheus` · `core.jihodoo.shop`을 더한다.
- 세 이름의 레코드가 이미 있으면 덮어쓰지 않고 실패한다.

### Nginx 전환

`nginx_image_digest`를 지정하면 WAS의 DB · Redis 경로가 Nginx 한 대로 바뀐다. 정책 원본은 저장소 밖에 있으므로 AWS 관리자가 추가한다.

- `storage_images`와 `redis_image_digest`가 이미 적용돼 있고 WAS가 정상이어야 한다. 둘 중 하나라도 null이면 plan이 실패한다.
- 서울 리전 ECR의 `tripadvisor/nginx` 저장소에 DockerSource 이미지를 게시한다. 시크릿은 필요 없다.
- 배포 키: `tripadvisor/nginx`의 `ecr:DescribeRepositories` · `ecr:DescribeImages`. Nginx EC2 역할(`aiops-host-nginx`)의 `iam:PassRole`은 Redis 때 추가한 `aiops-host-*` 범위에 든다.

직접 규칙 제거는 별도 적용으로 나눈다. 새 태스크가 Nginx 경로에서 실패하면 ECS가 직접 주소를 쓰는 옛 작업 정의로 롤백하는데, Terraform은 롤백된 서비스도 안정된 것으로 볼 수 있어 같은 적용에서 규칙을 지우면 돌아온 태스크가 DB를 잃는다.

1. `TFVARS_JSON`에 `nginx_image_digest`를 넣고 적용한다. 계획에서 `module.nginx[0]`과 `app_to_nginx_*` · `nginx_to_*` 규칙 생성, WAS 작업 정의 교체를 확인한다. 직접 규칙 삭제나 PgBouncer · PostgreSQL · Redis EC2 교체가 있으면 적용하지 않는다. 이 단계에서 WAS가 롤백되어도 직접 경로가 살아 있어 중단되지 않는다.
2. WAS가 Nginx 경로로 안정됐는지 확인한다.
   - DB: ECS 서비스가 새 작업 정의 리비전으로 실행 중이고 `/healthz`가 200이어야 한다. 배포 워크플로의 배포 후 확인이 둘 다 검사하며, 롤백됐으면 리비전 불일치로 실패한다.
   - Redis: 앱은 Redis 없이도 `/healthz`에 200을 돌려주므로 로그로 확인한다. `GET /api/v1/places`(목록 캐시 사용)를 두 번 호출한 뒤 새 태스크의 [WAS 로그](#was-로그-확인)에 `failed, falling back to source` 경고가 없어야 한다. 새 태스크의 첫 호출은 연결을 맺다가 경고를 한 번 남길 수 있으니, 이어진 호출에서도 나오면 실패로 본다.
3. `nginx_exclusive = true`를 넣고 적용한다. 계획은 `module.common`의 `app_to_pgbouncer` · `app_to_postgres` · `app_to_redis` 규칙 삭제(ingress · egress 합쳐 6개)뿐이어야 한다.

되돌리기는 역순이다. 먼저 `nginx_exclusive = false`를 적용해 직접 규칙을 되살리고, 다음에 `nginx_image_digest = null`을 적용한다. `nginx_exclusive = true`인 채로 다이제스트를 null로 바꾸면 plan이 실패하므로 순서를 건너뛸 수 없다.

| 이후의 변경 | 중단 구간 |
| --- | --- |
| Nginx 다이제스트 변경, `nginx_boot_generation` 증가, 컨테이너 호스트 부팅 템플릿 수정 | 옛 Nginx 삭제부터 새 Nginx 준비와 WAS 서비스 갱신까지 DB · Redis 전부 |
| `was_log_store_enabled` 켜기 · 끄기 | 위와 같고, MongoDB도 함께 교체되어 중단된다 |
| PgBouncer · PostgreSQL · Redis 교체 | 그 호스트의 교체 시간에 위 구간이 이어진다 |
| Nginx가 교체되는 적용에서 새 WAS 태스크가 실패 | ECS가 되돌리는 직전 작업 정의는 삭제된 옛 Nginx 주소를 가리켜 롤백으로 복구되지 않는다. 원인을 고쳐 다시 적용할 때까지 |
| 되돌리기의 두 번째 적용 (`nginx_image_digest = null`) | Nginx가 먼저 삭제되므로 WAS 서비스가 직접 주소로 갱신될 때까지 |

Nginx 부팅이 실패해 준비 게이트가 `FAIL`로 끝나면 원인을 고친 뒤 `nginx_boot_generation`을 1 올려 다시 적용한다. 처음 켤 때 실패했다면 WAS는 아직 직접 경로를 쓰고 있어 중단되지 않는다.

### 앱 로그 적재 경로

`was_log_store_enabled = true`는 WAS가 Nginx `27017`을 거쳐 MongoDB의 `aiops.app_logs`에 쓰는 경로를 연다. 로그를 보내는 WAS 쪽 전달기는 이 경로를 켠 뒤 [따로 붙인다](#로그-전달기). 이 절의 동작은 실제 AWS에서 검증하지 않았다.

**켜는 적용에서 MongoDB EC2와 Nginx EC2가 교체된다.** 옛 Nginx 삭제부터 새 Nginx 준비와 WAS 서비스 갱신까지 WAS는 DB와 Redis를 모두 잃고, MongoDB가 돌아올 때까지 코어도 MongoDB를 잃는다. 점검 시간에 적용한다.

1. `aiops/data` 시크릿(다른 이름은 `data_secret_name`)에 `MONGO_LOG_USER`와 `MONGO_LOG_PASSWORD`를 비어 있지 않은 문자열로 넣는다(줄바꿈 금지). 사용자 이름은 `MONGO_CORE_USER`와 달라야 한다. 키가 없으면 MongoDB 부팅이 `FAIL secret`으로 끝난다.
2. 로그 적재를 지원하는 DockerSource의 nginx · mongodb 이미지를 게시하고 다이제스트를 확인한다.
   - `27017`이 없는 옛 Nginx 이미지로 켜면 준비 확인이 `FAIL ready`로 끝난다. 옛 Nginx는 이미 삭제됐고 WAS는 새 주소로 갱신되지 않으므로, 고쳐서 다시 적용할 때까지 DB · Redis가 끊긴다.
   - 로그 적재를 지원하지 않는 옛 MongoDB 이미지로 켜도 `FAIL ready`로 끝난다. 지원하는 이미지의 다이제스트로 바꿔 다시 적용한다.
3. `TFVARS_JSON`에 새 `nginx_image_digest` · `mongodb_image_digest`와 `was_log_store_enabled = true`를 함께 넣어 한 번에 적용한다. 나눠 적용하면 교체와 중단이 두 번 일어난다. 상한을 바꾸려면 `was_log_store_capped_bytes`(바이트)도 넣는다. 1MiB(`1048576`) 이상이고 `mongodb_data_volume_size_gib`의 절반 이하여야 하며, 아니면 plan이 실패한다.
4. 계획에서 `app_to_nginx_mongodb` · `nginx_to_mongodb` 규칙 생성(ingress · egress 합쳐 4개), MongoDB · Nginx EC2 교체, WAS 작업 정의 교체를 확인한다. MongoDB 데이터 볼륨이나 네트워크 인터페이스의 교체 · 삭제가 있으면 적용하지 않는다. `data_replicas`에 `mongodb`가 있으면 새 `mongodb_image_digest`로 instance refresh가 떠 있는 멤버도 교체한다.
5. 적용 뒤 [Nginx 전환](#nginx-전환)의 2번과 같은 방법으로 WAS의 DB · Redis 경로를 확인한다. 전달기를 붙이기 전까지 로그 경로 자체(Nginx → MongoDB 연결, 계정 인증)는 확인되지 않는다.

- **MongoDB만 부팅에 실패한 경우**: Nginx는 MongoDB의 준비를 기다리지 않으므로 WAS의 DB · Redis 경로는 돌아온다. 원인을 고치고 `mongodb_boot_generation`을 1 올려 다시 적용한다.
- **상한 변경**: `was_log_store_capped_bytes`를 바꾸면 MongoDB EC2만 교체된다. 줄이면 넘치는 오래된 로그가 지워진다.
- **끄기**: `was_log_store_enabled = false`를 적용하면 두 EC2가 다시 교체되고 같은 중단이 생긴다. 이미 만든 계정과 `app_logs` 컬렉션은 MongoDB에 남는다. `nginx_image_digest`나 `mongodb_image_digest`를 null로 바꾸려면 먼저 끄거나 같은 적용에서 끈다. 전달기를 붙였으면 `fluentd_image_digest`를 먼저 null로 적용한다.

### WAS 로그 확인

- 전달기를 켠 배포(`fluentd_image_digest` 지정): MongoDB `aiops.app_logs`. 코어의 로그 조회 도구가 읽는 곳이다.
- 켜지 않은 배포: 태스크가 실행된 호스트의 컨테이너 로그(`docker logs`)뿐이다. 파일은 10MB 3개까지만 남고, 호스트가 교체되면 함께 사라진다. 멈춘 태스크의 로그는 ECS 에이전트가 컨테이너를 정리하는 약 3시간 뒤에 지워진다.

이 변경을 적용하면 남아 있던 CloudWatch 로그 그룹 `/ecs/<name>-was`가 그 안의 로그와 함께 지워지고, `awslogs`를 쓰는 사이드카 이전 작업 정의로는 롤백할 수 없다. 첫 적용에는 배포 키에 로그 그룹 조회 · 삭제 권한이 아직 필요하다.

### 로그 전달기

`fluentd_image_digest`를 넣으면 WAS 태스크에 Fluentd 컨테이너(FireLens)가 붙고, WAS 로그가 위 경로로 간다. null이면 [호스트에만 남는다](#was-로그-확인). 실제 AWS에서 검증하지 않았다.

- **선행 조건**: `was_log_store_enabled = true`가 이미 적용돼 있어야 한다. `aiops/was` 시크릿(다른 이름은 `was_secret_name`)에 `aiops/data`와 같은 값의 `MONGO_LOG_USER` · `MONGO_LOG_PASSWORD`를 **먼저** 넣는다. 없으면 새 태스크가 뜨지 못한다. ECR `tripadvisor/fluentd`에 이미지를 게시하고, 배포 키에 그 저장소의 `ecr:DescribeRepositories` · `ecr:DescribeImages`를 준다.
- **적용**: 값을 넣거나 바꾸거나 빼면 WAS 태스크가 순차 교체된다. **Nginx가 교체되는 적용과 함께 하지 않는다.** 새 태스크가 실패하면 ECS가 삭제된 옛 Nginx 주소를 쓰는 작업 정의로 되돌리기 때문이다.
- **로그 위치**: 붙인 뒤의 WAS 로그는 [MongoDB에 있다](#was-로그-확인). 전달기 자신의 로그는 호스트의 `docker logs`로 본다.
- **메모리**: 태스크 메모리는 864 MiB(전달기 상한 160 MiB 포함)다. `t3.small`의 등록 메모리 1894 MiB에서 cAdvisor 몫 128 MiB를 뺀 자리에 태스크 2개가 들어가게 잡았다. 1894는 배포 전 추정값이므로, 배포 후 `aws ecs describe-container-instances`의 `registeredResources` 중 `MEMORY`로 확인한다.

### PostgreSQL 복제본

`data_replicas = ["postgres"]`는 복제본 대기 노드(0대로 시작)와 Nginx의 읽기 포트 `5433`, WAS의 `DB_READ_URL`, 코어의 조정 권한을 함께 켠다. 구성은 [README](../README.md#postgresql-복제본-대기-노드)에 있다. 이 절의 동작은 실제 AWS에서 검증하지 않았다.

1. `5433`을 여는 DockerSource의 nginx 이미지를 ECR에 게시하고 `nginx_image_digest`를 그 다이제스트로 바꾼다. `5433`이 없는 옛 이미지로 3번을 적용하면 Nginx 준비 확인이 `FAIL ready`로 끝나 적용이 실패하고, 옛 Nginx는 이미 지워져 WAS가 DB · Redis를 잃는다.
2. 읽기 분리가 든 WAS 릴리스를 배포한다. 그 전의 릴리스는 `DB_READ_URL`을 무시하고 모두 `DB_URL`로 접속한다.
3. `TFVARS_JSON`에 `data_replicas = ["postgres"]`를 넣고 적용한다. 계획에서 `module.postgres_replica[0]`, `app_to_nginx_postgres_read` · `postgres_to_postgres` 규칙 생성, Nginx EC2 · WAS 작업 정의(코어를 켰으면 코어 EC2도) 교체를 확인한다. **Nginx가 교체되는 동안 WAS의 DB · Redis 경로가 끊긴다**([위 표](#nginx-전환)). 1번의 다이제스트 변경과 한 번에 적용하면 중단도 한 번이다. PostgreSQL · PgBouncer · Redis EC2 교체가 있으면 적용하지 않는다.
4. 노드를 띄운다. 코어가 `AUTO`면 정책에 따라 스스로 올리고, 직접 하려면 아래를 실행한다.

   - 코어가 올리려면 `core_llm`과 `storage_exporter_images`의 `postgres` · `node`가 필요하다. `core_llm`이 null이면 모든 판단이 `NO_ACTION`이고, 연결 수 · 락 알림은 `postgres`, CPU 알림은 `node` 지표가 없으면 나지 않는다.
   - 노드가 뜨고 데이터를 다 받을 때까지 `5433`의 새 연결은 PgBouncer로 간다. 그 뒤에도 전환은 즉시가 아니다. Nginx는 새 TCP 연결마다 업스트림을 고르므로, WAS 읽기 풀이 이미 맺은 연결은 다시 만들어질 때까지 primary에 남는다(풀의 기본 연결 수명으로 보아 최대 30분가량으로 추정하며 실측하지 않았다).

   ```bash
   aws autoscaling set-desired-capacity --region ap-northeast-2 --auto-scaling-group-name aiops-host-postgres-replica --desired-capacity 1
   ```

운영할 때 알아 둘 것은 다음과 같다.

- **준비 표시**: 노드의 `READY`는 컨테이너가 떴다는 뜻일 뿐 복제가 됐다는 뜻이 아니다. 적용도 노드를 기다리지 않는다. 두 DB 호스트에는 관리 접속 경로가 없으므로 `storage_exporter_images`의 `postgres`를 켜고 Prometheus에서 primary의 `pg_stat_replication_*` 지표에 `application_name="walreceiver"`, `state="streaming"` 라벨을 가진 계열이 있는지로 확인한다. 지표가 있다는 것만으로는 부족하다. 처음 데이터를 받는 동안에도 `application_name="pg_basebackup"`, `state="backup"`으로 생긴다.
- **복구 중의 거절**: 복제본이 포트를 연 채 복구 중이면 연결을 거절하는 짧은 구간이 있다. Nginx는 TCP 연결이 실패할 때만 PgBouncer로 넘기므로 그동안의 읽기는 실패할 수 있다.
- **축소**: 최신 코어는 `AUTO`에서 한가한 상태가 이어지면 노드를 0대로 내릴 수 있다. 사람이 올려 둔 노드도 같다([조건](core.md#켜기)). 직접 내리려면 위 명령을 `--desired-capacity 0`으로 실행한다.
- **다시 받기(1 → 0 → 1)**: 부팅에 실패한 노드는 자동으로 교체되지 않는다. 뒤처짐이 이미지의 `wal_keep_size`(512MB)를 넘어 복제가 끊겨도 스스로 돌아오지 않는다. `PG_REPLICATION_PASSWORD`를 바꾼 경우도 같다. 복제본은 처음 데이터를 받을 때의 비밀번호를 설정에 남겨 두므로, primary에 새 비밀번호가 반영된 뒤 다시 연결할 때 인증 실패를 반복한다. 세 경우 모두(비밀번호는 primary에 반영된 뒤) 0으로 내려 노드가 종료된 것을 확인한 뒤 1로 올린다.
- **primary 교체**: primary의 주소가 바뀌면 launch template 새 버전이 만들어지고 instance refresh가 떠 있는 노드를 교체해 처음부터 다시 받는다. `storage_exporter_images`의 `node` · `postgres`를 바꿔도 같다.
- **스팟**: 노드는 스팟이라 회수되거나 용량이 없으면 0대가 될 수 있다. 그동안 읽기는 PgBouncer로 간다.
- **끄기**: `data_replicas`에서 `postgres`를 빼고 적용하면 Nginx와 코어 EC2, WAS 작업 정의가 다시 교체되어 3번과 같은 중단이 생긴다. `storage_images`나 `nginx_image_digest`를 null로 바꾸기 전에, 또는 같은 적용에서 비워야 한다.

배포 키: 이미지 · 시크릿 조회와 `aiops-host-*` 역할의 `iam:PassRole`은 Storage · Redis 때의 범위에, 네트워크 인터페이스는 MongoDB 때의 범위에, launch template · Auto Scaling 그룹 · 스팟은 [WAS 호스트](#was-호스트의-확장과-스팟)와 같은 범위에 든다. 새로 필요한 것은 launch template이 바뀔 때 Terraform이 부르는 `autoscaling:StartInstanceRefresh` · `autoscaling:DescribeInstanceRefreshes` · `autoscaling:CancelInstanceRefresh`다. 정책 원본이 저장소 밖에 있어 이미 허용돼 있는지는 확인하지 못했다.

### Redis 복제본

`data_replicas`에 `redis`를 넣으면 복제본 대기 노드(0대로 시작), `redis → redis` 6379 규칙, 코어의 조정 권한이 생긴다. 구성은 [README](../README.md#redis-복제본-대기-노드)에 있다. 이 절의 동작은 실제 AWS에서 검증하지 않았다.

1. `redis_image_digest`는 `REDIS_PRIMARY_HOST`를 지원하는 DockerSource의 redis 이미지여야 한다. 옛 이미지면 노드가 복제본이 아니라 빈 primary로 뜨고 준비 확인은 통과한다. 다이제스트를 바꾸면 Redis EC2가 교체되고, Nginx를 켠 구성에서는 Nginx도 교체된다([위 표](#nginx-전환)).
2. `TFVARS_JSON`의 `data_replicas`에 `redis`를 추가해 적용한다(PostgreSQL도 쓰면 `["postgres", "redis"]`). 계획에서 `module.redis_replica[0]`, `redis_to_redis` 규칙 생성, 코어를 켰으면 코어 EC2 교체를 확인한다. Redis · Nginx EC2나 WAS 작업 정의의 교체가 있으면 적용하지 않는다(같은 적용에서 다이제스트를 바꾼 경우는 제외).
3. 노드를 띄운다. 코어가 `AUTO`면 정책에 따라 스스로 올리고, 직접 하려면 아래를 실행한다.

   ```bash
   aws autoscaling set-desired-capacity --region ap-northeast-2 --auto-scaling-group-name aiops-host-redis-replica --desired-capacity 1
   ```

   - 코어가 올리려면 `core_llm`과 `host_exporter_images`의 `node`가 필요하다. 노드 증설을 판단하는 Redis 알림은 호스트 CPU이고, 메모리 알림은 통지만 한다. 앱이 복제본을 읽지 않으므로 노드를 늘려도 primary의 CPU는 내려가지 않는다.

운영할 때 알아 둘 것은 다음과 같다.

- **준비 표시**: 노드의 `READY`는 컨테이너가 떴다는 뜻일 뿐 복제가 됐다는 뜻이 아니다. 적용도 노드를 기다리지 않는다. `host_exporter_images`의 `redis`를 켜고 Prometheus에서 복제본의 `redis_master_link_up`이 1인지로 확인한다. primary의 `redis_connected_slaves`만으로는 부족하다. 동기화를 기다리는 복제본(`slave_state="wait_bgsave"`)도 센다. 보조로 primary의 `redis_connected_slave_offset_bytes`에 `slave_state="online"` 라벨을 가진 계열이 있는지 본다(두 확인 모두 실제 배포에서 해 보지 않았다).
- **축소**: 최신 코어는 `AUTO`에서 한가한 상태가 이어지면 노드를 0대로 내릴 수 있다. 사람이 올려 둔 노드도 같다([조건](core.md#켜기)). 직접 내리려면 위 명령을 `--desired-capacity 0`으로 실행한다.
- **다시 띄우기(1 → 0 → 1)**: 부팅에 실패한 노드는 자동으로 교체되지 않는다. 0으로 내려 노드가 종료된 것을 확인한 뒤 1로 올린다.
- **스팟**: 노드는 스팟이라 회수되거나 용량이 없으면 0대가 될 수 있다. 앱은 primary만 쓰므로 영향이 없다.
- **primary 교체**: primary의 주소가 바뀌면 launch template 새 버전이 만들어지고 instance refresh가 떠 있는 노드를 교체한다. `host_exporter_images`의 `node` · `redis`를 바꿔도 같다.
- **비밀번호 교체**: `aiops/data`(`data_secret_name`)와 `aiops/was`(`was_secret_name`)의 `REDIS_PASSWORD`를 같은 값으로 바꾼다. Redis 두 호스트는 컨테이너를 시작할 때, WAS는 태스크를 시작할 때 읽는다. WAS 쪽을 빠뜨리면 앱은 오류 없이 DB 조회로 넘어가 알아채기 어렵다.
  - primary에 Terraform으로 반영하려면 `redis_boot_generation`을 1 올려 적용한다. primary의 주소가 바뀌어 instance refresh가 떠 있는 복제본도 교체하므로 수동 0 → 1은 필요 없고, WAS 태스크도 새 주소를 받으며 교체된다.
  - 주소가 그대로인 컨테이너 재시작으로 primary에 반영됐으면 떠 있는 복제본은 인증에 실패한다. 0으로 내려 종료를 확인하고 1로 올린 뒤, WAS 태스크도 교체한다.
- **끄기**: `data_replicas`에서 `redis`를 빼고 적용하면 코어 EC2가 다시 교체된다. `redis_image_digest`를 null로 바꾸기 전에, 또는 같은 적용에서 빼야 한다.

배포 키는 [PostgreSQL 복제본](#postgresql-복제본) 끝에 적은 범위와 같다.

### MongoDB 비투표 멤버

`data_replicas`에 `mongodb`를 넣으면 두 번째 멤버의 대기 노드(0대로 시작), `mongodb → mongodb` 27017 규칙, 코어의 조정 권한이 생긴다. 구성은 [README](../README.md#mongodb-비투표-멤버-대기-노드)에 있다. 이 절의 동작은 실제 AWS에서 검증하지 않았다.

1. `mongodb_image_digest`는 `MONGO_PRIMARY_ADDR`를 지원하는 DockerSource의 mongodb 이미지여야 한다. 옛 이미지면 노드가 합류하지 않은 채 뜨고 준비 확인은 통과한다. 다이제스트를 바꾸면 MongoDB EC2가 교체되고 그동안 MongoDB가 중단된다.
2. `TFVARS_JSON`의 `data_replicas`에 `mongodb`를 추가해 적용한다. 시크릿에 새로 넣을 키는 없다. 계획에서 `module.mongodb_replica[0]`, `mongodb_to_mongodb` 규칙 생성, 코어를 켰으면 코어 EC2 교체를 확인한다. MongoDB EC2나 데이터 볼륨의 교체가 있으면 적용하지 않는다(같은 적용에서 다이제스트를 바꿔 EC2만 교체되는 경우는 제외).
3. 노드를 띄운다. 코어가 `AUTO`면 정책에 따라 스스로 올리고, 직접 하려면 아래를 실행한다.

   ```bash
   aws autoscaling set-desired-capacity --region ap-northeast-2 --auto-scaling-group-name aiops-host-mongodb-replica --desired-capacity 1
   ```

   - 코어가 올리려면 `core_llm`과 `host_exporter_images`의 `node`가 필요하다. 노드 증설을 판단하는 MongoDB 알림은 호스트 CPU다. 앱이 멤버를 읽지 않으므로 노드를 늘려도 primary의 CPU는 내려가지 않는다.

운영할 때 알아 둘 것은 다음과 같다.

- **준비 표시**: 노드의 `READY`는 컨테이너가 떴다는 뜻일 뿐 합류했다는 뜻이 아니다. 적용도 노드를 기다리지 않는다. `host_exporter_images`의 `mongodb`를 켜고 Prometheus에서 `member_idx="<멤버 주소>:27017"` 라벨의 `mongodb_rs_members_state`가 2(`SECONDARY`)인지로 확인한다. 5(`STARTUP2`)면 초기 동기화 중이다. 동기화 초반에는 모니터 계정이 아직 복제되지 않아 멤버의 수집기가 인증하지 못하므로, 그 수집기에서는 `mongodb_rs_members_state` 없이 `mongodb_up` 0만 보인다.
- **축소**: 최신 코어는 `AUTO`에서 한가한 상태가 이어지면 노드를 0대로 내릴 수 있다. 사람이 올려 둔 노드도 같다([조건](core.md#켜기)). 직접 내리려면 위 명령을 `--desired-capacity 0`으로 실행한다. 멤버는 목록에서 빠진 뒤 내려간다.
- **목록에 남은 멤버**: 강제 종료되거나 primary에 닿지 못한 채 내려가면 목록에 남는다. primary의 쓰기와 선출에는 영향이 없고, 노드가 다시 뜨면 같은 주소로 이어서 쓴다.
- **다시 띄우기(1 → 0 → 1)**: 부팅에 실패한 노드는 자동으로 교체되지 않는다. 0으로 내려 노드가 종료된 것을 확인한 뒤 1로 올린다.
- **스팟**: 노드는 스팟이라 회수되거나 용량이 없으면 0대가 될 수 있다. 앱은 primary만 쓰므로 영향이 없다.
- **교체**: `mongodb_image_digest`나 `host_exporter_images`의 `node` · `mongodb`를 바꾸면 instance refresh가 떠 있는 노드도 교체한다. `mongodb_boot_generation`만 올리면 primary의 주소가 그대로라 멤버는 교체되지 않는다.
- **비밀 교체**: 두 노드 모두 컨테이너를 시작할 때만 시크릿을 읽는다. primary에는 `mongodb_boot_generation`을 1 올려 적용하면 반영된다. 값마다 순서가 다르다.
  - 모니터 비밀번호: 시크릿을 바꾸고 primary에 반영한 뒤, 떠 있는 멤버를 0으로 내려 종료를 확인하고 1로 올린다.
  - `MONGO_KEYFILE`: 멤버를 0으로 내려 종료를 확인하고, 시크릿을 바꾸고, primary에 반영한 뒤 1로 올린다. 옛 키를 쓰는 멤버가 떠 있는 채로 primary에 먼저 반영하면 primary가 `PRIMARY`가 되지 못해 쓰기를 받지 못한다. 이때는 멤버를 0으로 내리면 돌아온다.
- **끄기**: 먼저 0으로 내려 노드가 종료된 것을 확인한 뒤 `data_replicas`에서 `mongodb`를 빼고 적용한다. 떠 있는 채로 빼면 이탈하기 전에 27017 규칙이 지워져 멤버가 목록에 남을 수 있다. 고정 주소도 함께 지워지므로 다시 켜면 새 주소로 합류하고 옛 주소는 목록에 그대로 남는다. 지금은 MongoDB에 관리자로 접속할 경로가 없어 지울 수 없지만, 투표권이 없어 primary의 쓰기와 선출에 영향이 없으므로 남겨 두어도 된다. 코어를 켰으면 코어 EC2가 다시 교체된다. `mongodb_image_digest`를 null로 바꾸기 전에, 또는 같은 적용에서 빼야 한다.

배포 키는 [PostgreSQL 복제본](#postgresql-복제본) 끝에 적은 범위와 같다.

### 컨테이너 호스트의 지표 수집기

Redis · Nginx · MongoDB EC2의 수집기는 `TFVARS_JSON`의 `host_exporter_images`에 `node`, `redis`, `nginx`, `mongodb` 다이제스트를 넣어 켠다(값은 `env/terraform.tfvars.example`). 키를 빼거나 null로 두면 그 수집기는 뜨지 않는다. 수집기 목록과 태그 형식은 [README](../README.md#지표-수집기와-수집-대상-태그)에 있다.

- 공개 레지스트리에서 받으므로 ECR 게시나 배포 키 권한 추가는 필요 없다. 다이제스트가 실제로 있는지는 plan이 확인하지 않는다. 틀리면 배포는 성공하고 수집기만 30초마다 pull을 다시 시도하므로 적용 뒤 EC2의 `systemctl status aiops-<수집기>-exporter`로 확인한다.
- **`node` 다이제스트를 넣거나 바꾸거나 빼면 켜져 있는 세 EC2가 모두 교체된다.** 나머지는 자기 EC2만 교체하지만 `redis`는 Redis 주소가 바뀌어 Nginx EC2도 교체된다. 교체되는 동안 Nginx를 쓰는 WAS는 DB · Redis를 잃고(위 표), MongoDB도 중단된다. Redis 캐시는 비어서 시작하고 MongoDB 데이터와 사설 IP는 유지된다. 네 값을 한 번에 넣고 적용 시점을 정해 둔다.
- 이미 `storage_exporter_images`를 쓰는 Storage에 이 버전을 처음 적용하면 켜 둔 수집기에 따라 결과가 다르다. 데이터 볼륨은 유지되지만 교체되는 동안 DB가 중단되므로 계획을 확인하고 적용 시점을 정해 둔다.
  - `postgres`를 켰으면 수집기 서비스 정의가 바뀌어 PostgreSQL EC2가 교체되고, 새 주소를 받는 PgBouncer EC2도 교체된다.
  - `pgbouncer`만, 또는 `node`와 함께 켰으면 PgBouncer EC2만 교체된다.
  - 두 경우 모두 바뀐 주소가 Nginx EC2(켠 경우)의 교체와 WAS 작업 정의의 교체로 이어진다(위 표).
  - `node`만 켰으면 `MetricsRole` · `MetricsTargets` 태그만 추가된다. 계획에서 두 Storage EC2가 교체가 아니라 제자리 변경(`~`)인지 확인한다.

컨테이너별 CPU · 메모리는 `TFVARS_JSON`의 `cadvisor_image_digest`에 `gcr.io/cadvisor/cadvisor:v0.55.1`의 다이제스트를 넣으면 cAdvisor(`9101`)로 수집한다. 대상은 PostgreSQL · PgBouncer · Redis · Nginx · MongoDB(복제본 포함) · 코어 · 모니터링 EC2다. 넣거나 바꾸거나 빼면 **이 EC2가 모두 교체**되어 WAS가 DB · Redis를 잃고 모니터링의 지표 기록이 사라지므로 적용 시점을 정해 둔다. 이 값을 넣지 않아도, 대상 발견 스크립트가 바뀐 이 버전을 처음 적용할 때 모니터링 EC2는 한 번 교체된다. WAS의 ECS 호스트(두 호스트 그룹)도 대상이며 태스크 몫에서 128MiB를 뺀다. ECS 호스트는 launch template만 바뀌고 떠 있는 호스트는 교체되지 않으므로, `primary` 호스트는 운영자가 직접 교체해야 수집기가 뜬다.

## 변경 계획과 적용

1. 상태 버킷과 잠금 테이블, 위 정적 키 secret을 먼저 준비한다. GitHub Actions 저장소 Variables에 `PROJECT_ACCOUNT`(12자리 문자열), `STATE_BUCKET`, `LOCK_TABLE`을 지정한다. Secret `TFVARS_JSON`에 검토한 환경 입력을 JSON 객체로 저장한다. 예제의 모든 환경 설정을 반영하고 `aws_account_id`, `region`은 반드시 명시한다. `env/*.tf`에 선언되지 않은 키가 있으면 계획 전에 키 이름을 알리고 실패한다. 운영 중인 설정을 일부 생략하면 기본값으로 되돌아갈 수 있다. 애플리케이션 비밀번호는 여기에 넣지 않는다.
2. main에 병합한 뒤 **Actions → Reviewed infrastructure → Run workflow**에서 main을 선택한다. 기본값은 plan 전용이다. 상태 버킷, 테이블과 AWS 인증 정보는 자동으로 생성되지 않는다.
3. 적용 전에 apply를 끈 실행에서 plan 요약과 해당 커밋의 코드, 변수 변경을 검토한다. 적용 시에는 같은 화면에서 apply를 선택한다. 요약은 리소스 주소와 작업 목록만 표시한다. 생성·삭제 이유를 판단하기 어렵다면 적용하지 말고 신뢰할 수 있는 로컬 환경에서 동일한 구성으로 상세 계획을 확인한다.
4. apply 작업은 승인 대기 없이 시작해 다시 계획한다. 시각 필드를 제외한 JSON 계획과 백엔드 설정의 SHA-256, main 커밋을 대조한다. 순서에 의미가 없는 `relevant_attributes`는 정렬해서 계산한다. 두 작업 로그의 `Plan sections:` 줄에서 어느 구획의 해시가 달라졌는지 비교할 수 있다. 구획 해시는 실행 입력(`TFVARS_JSON`)을 키로 건 값이라 같은 입력을 받은 두 작업끼리만 비교할 수 있다. 일치하는 경우에만 방금 만든 계획 파일을 적용한다. 차이가 있으면 중단한다. 자동으로 다시 시도하지 않는다. 이 대조는 같은 실행의 plan 작업과의 비교이며, 앞서 검토한 별도 실행과는 비교하지 않는다.
5. 실행 중인 작업은 취소하지 않고 직렬 처리한다. 실패 시 원격 상태와 실제 변경 사항을 먼저 확인하고 새 계획을 만든다. 이전 상태 파일을 덮어쓰지 않는다.

### 전체 삭제

같은 화면에서 destroy만 선택하면 `terraform plan -destroy`로 삭제 계획만 만들고 끝난다. 요약 제목에 `DESTROY`가 표시된다. destroy와 apply를 함께 선택하면 일반 적용과 같이 apply 작업이 삭제 계획을 다시 만들고, 지문과 main 커밋이 일치할 때만 삭제한다. 삭제 뒤에는 배포 후 확인을 건너뛴다.

- 삭제 방지(`prevent_destroy`)가 걸린 리소스(`mongodb_ha`의 데이터 볼륨, 이 구성이 직접 만든 ECR 저장소)가 상태에 있으면 삭제 계획이 실패한다. 기존 ECR 저장소를 쓰는 구성에서는 ECR 저장소가 해당하지 않는다. 의도된 보호이므로 워크플로에서 우회하지 않는다.
- Storage의 PostgreSQL 데이터 볼륨과 `mongodb_image_digest`로 만든 MongoDB 데이터 볼륨은 삭제 방지 대상이 아니다. 삭제하면 AWS가 마지막 스냅샷(`final_snapshot`)을 남기고 볼륨을 지운다. 스냅샷은 자동으로 정리되지 않는다.
  - PostgreSQL: 다시 적용하면 `Name` 태그가 `<name>-postgres-data`인 완료된 스냅샷 중 가장 최근 것으로 볼륨을 만들어 데이터를 이어 쓴다. 없으면 빈 볼륨으로 초기화한다. 이미 있는 볼륨은 새 스냅샷이 생겨도 교체되지 않는다. `postgres_data_volume_size_gib`가 스냅샷의 볼륨 크기보다 작으면 생성이 실패한다.
    - 한 번의 적용에서 볼륨이 교체되면(AZ · 데이터 서브넷 변경, `-replace`) 새 볼륨은 방금 남긴 스냅샷이 아니라 계획 시점에 있던 그 이전 스냅샷으로 만들어진다(없으면 빈 볼륨). `snapshot_id`는 계획 때 정해지고 마지막 스냅샷은 적용 중 볼륨을 지울 때 생기기 때문이다. 이런 변경은 destroy와 apply를 나눠 실행한다.
    - 복원된 DB의 앱 계정 · 비밀번호 · DB 이름은 스냅샷 시점의 것이다. 그 사이 `aiops/was`의 DB 계정 값이나 `was_db_name`을 바꾸면 준비 검사가 실패한다. 빈 DB로 시작하려면 같은 `Name` 태그의 스냅샷을 먼저 모두 지운다.
  - MongoDB: 다시 적용해도 복원하지 않으므로 빈 상태로 새로 초기화된다.
- ECS 태스크 정의는 `skip_destroy = true`라 삭제 뒤에도 태스크 정의 리비전이 AWS에 남는다.
- 삭제 계획도 data source를 읽으므로 검토된 릴리스 이미지, Storage 이미지, WAS 시크릿, 인증서처럼 조회 대상이 먼저 사라졌으면 삭제 계획이 실패할 수 있다.
- bootstrap이 관리하는 상태 버킷과 잠금 테이블은 대상이 아니다.
- 삭제가 `waiting for ECS Service ... (last state: 'DRAINING')` 시간 초과로 실패하고 ECS 컨테이너 인스턴스의 `agentConnected`가 `false`이면, app 서브넷의 NAT 경로가 서비스보다 먼저 지워져 에이전트가 태스크 정지를 보고하지 못하는 상태일 수 있다. 지금 구성은 서비스를 먼저 지우지만 이미 멈춘 삭제는 다시 실행해도 풀리지 않는다. 그 클러스터의 컨테이너 인스턴스를 강제로 등록 해제(`aws ecs deregister-container-instance --force`)한 뒤 삭제를 다시 실행한다. 이 복구 절차는 실제 AWS에서 검증하지 않았다.

로컬에서 `python -B -m unittest discover -s scripts`로 AWS 연결 없이 배포 전 검사 로직을 실행한다.


## WAS 릴리스

백엔드 담당자는 빌드에 성공한 `tripadvisor/was-api`의 전체 커밋 태그와 ECR 다이제스트를 전달한다. OCI 인덱스의 경우 태그에 연결된 최상위 다이제스트를 사용한다. AIOps에서는 Terraform만 태스크 정의와 서비스 버전을 갱신한다.

1. 팀의 `TFVARS_JSON`에는 `existing_ecr_repository_name = "tripadvisor/was-api"`, 포트 8080, 경로 `/healthz`, `app_image_tag = null`에 해당하는 JSON 값을 넣는다. `was_release`는 이 파일에 덮어쓰지 않는다.
2. [TripAdvisor ECR 푸시 기록](https://github.com/00sUltimate/TripAdvisor/actions/runs/49472070228)의 커밋 태그와 다이제스트가 릴리스 파일에 지정되어 있다. 서울 리전에서 이 태그가 여전히 같은 다이제스트를 가리키는지 확인한다. Terraform도 배포 계획에서 불일치를 거부한다.

```powershell
$release = (Get-Content -Raw env/was-release.auto.tfvars.json | ConvertFrom-Json).was_release
$digest = aws ecr describe-images --region ap-northeast-2 --repository-name tripadvisor/was-api --image-ids "imageTag=$($release.tag)" --query 'imageDetails[0].imageDigest' --output text
if ($LASTEXITCODE -ne 0 -or $digest -ne $release.digest) { throw "WAS image mismatch" }
```

3. `env/was-release.auto.tfvars.json`은 로컬 Terraform도 자동으로 읽는다. 새 버전은 `was_release`를 `{"tag":"<전체 커밋 SHA>","digest":"sha256:<64자리 해시>"}`로 바꿔 PR을 올린다.
4. main 병합만으로는 배포가 시작되지 않는다. 최초 배포와 HTTPS 전환, 새 버전 릴리스 모두 PR을 병합한 뒤 **Reviewed infrastructure** 워크플로를 `apply`를 끄고 수동 실행해 계획을 확인하고 `apply`를 켜 다시 실행한다. 새 버전 릴리스의 계획에 ECS 태스크 정의 교체와 서비스 업데이트 외의 변경이 있으면 적용하지 않고, 그 변경을 따로 검토한다.
5. 이전 태스크 정의는 복구를 위해 남긴다. 롤백 보존 기간을 정한 후 미사용 리비전과 이미지 정리는 별도로 진행한다. 이전에 사용한 태그를 덮어쓰지 않는다.


### 1단계 · ECS 기동 준비

- 검토된 WAS 릴리스는 기본적으로 HTTPS와 Route 53 별칭을 함께 생성한다. 인증서가 준비됐다면 아래 시크릿을 준비하고 2단계까지 한 번에 계획한다. 인증서 발급 전에 ECS부터 기동하려면 `TFVARS_JSON`에 `"was_https_enabled": false`를 명시한다.
- 서울 리전의 Secrets Manager에 AWS 관리 키로 암호화한 JSON 시크릿을 준비한다. 기본 이름은 `aiops/was`이며 다른 이름은 `was_secret_name`으로 지정한다. Terraform에는 이름과 ARN만 전달한다. [ECS의 JSON 키 주입](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/secrets-envvar-secrets-manager.html)에 필요한 에이전트 1.37.0 이상을 사용한다. 비밀값을 바꾼 뒤에는 태스크를 교체해야 한다.

| 키 | 준비 조건 |
| --- | --- |
| `DB_URL` | `storage_images`를 지정해 Terraform이 PgBouncer를 만드는 구성에서는 시크릿에 넣지 않는다. 시크릿에 남아 있는 `DB_URL` 키는 무시된다. Terraform이 `jdbc:postgresql://<PgBouncer 사설 IP, Nginx를 켜면 Nginx 사설 IP>:6432/<was_db_name>`을 태스크 환경 변수로 넣는다 (`was_db_name` 기본값 `tripadvisor`). 그렇지 않으면 태스크에서 접근 가능한 PostgreSQL JDBC 주소를 넣는다. PgBouncer를 쓰면 사설 쓰기 엔드포인트와 포트 6432를 지정한다. |
| `DB_USERNAME`, `DB_PASSWORD` | 대상 DB의 접속 계정. 첫 기동 전 Flyway 마이그레이션 권한과 백업을 점검한다. `storage_images`를 지정한 구성에서는 Storage EC2도 부팅 때 이 두 키를 읽어 데이터 볼륨의 첫 초기화 때 앱 계정(DB 소유자)을 만들고 PgBouncer 인증에 쓴다. 이름은 `postgres`, `replicator`, `pgmonitor`, `pgstats`가 아니어야 하고 줄바꿈을 넣지 않는다. 초기화 뒤에 `DB_PASSWORD`만 바꾸면 PostgreSQL 계정은 예전 비밀번호로 남아 PgBouncer 인증이 깨지므로 PostgreSQL 계정 비밀번호도 같은 값으로 바꿔야 한다. |
| `DB_DIRECT_URL` | 시크릿 키가 아니다. `storage_images`를 지정한 구성에서만 Terraform이 `jdbc:postgresql://<PostgreSQL 사설 IP, Nginx를 켜면 Nginx 사설 IP>:5432/<was_db_name>`을 태스크 환경 변수로 넣는다. 앱은 Flyway와 Spring Batch 메타데이터에만 이 직결 주소를 쓰고 계정은 `DB_USERNAME`, `DB_PASSWORD`를 그대로 쓴다. 그 밖의 구성에서는 주입하지 않으며 앱은 모두 `DB_URL`로 접속한다. |
| `DB_READ_URL` | 시크릿 키가 아니다. `data_replicas`에 `postgres`를 지정한 구성에서만 Terraform이 `jdbc:postgresql://<Nginx 사설 IP>:5433/<was_db_name>`을 태스크 환경 변수로 넣는다. 앱은 읽기 전용 트랜잭션만 이 주소로 보내고 계정은 `DB_USERNAME`, `DB_PASSWORD`를 그대로 쓴다. |
| `REDIS_PASSWORD` | `redis_image_digest`를 지정한 구성에서만 읽는다. `aiops/data`의 `REDIS_PASSWORD`와 같은 값. `REDIS_HOST` · `REDIS_PORT`는 시크릿 키가 아니며 Terraform이 Redis 사설 주소(Nginx를 켜면 Nginx 사설 주소)와 6379를 태스크 환경 변수로 넣는다. |
| `JWT_SECRET` | 백엔드가 요구하는 32바이트 이상의 임의 서명 키 |
| `DATA_GO_KR_SERVICE_KEY` | TourAPI 디코딩 인증키 |

- 태스크 실행 역할은 지정한 시크릿 읽기와 이미지 풀을 담당한다. 배포 키에 시크릿 메타데이터와 IAM 조회가 필요하다. 또 전용 실행 역할과 인라인 정책, 리스너 규칙을 관리하고 해당 역할을 ECS에 전달할 수 있어야 한다. 개발자 PC의 `.env`를 복사하지 않는다.
- 최초 기동은 `primary` 호스트 그룹의 온디맨드 EC2 한 대에서 태스크 1개를 실행한다. `scale-out` 그룹은 0대로 시작한다. 평시에는 호스트, 태스크, 가용 영역이 모두 하나라 이중화가 없다. 태스크의 초기값은 CPU 512 유닛, 메모리 768 MiB, 기동 유예 180초다. `was_https_enabled = false`로 먼저 배포할 때는 ACM과 Route 53 조회를 건너뛴다. 이 경우 main의 수동 계획을 확인하고 적용한 뒤 ALB DNS의 `GET /healthz`는 200, 일반 HTTP 요청은 404인지 확인한다.
- 태스크 수 1은 서비스를 만들 때만 적용되고 이후 값은 Terraform이 무시한다. 오토 스케일링의 최대치 4도 처음 만들 때만 적용되고, 코어가 올린 값을 Terraform이 되돌리지 않는다. plan과 apply 작업 사이에 태스크 수 · 최대치나 `scale-out` 호스트 수가 바뀌면 계획 지문이 달라져 적용이 멈출 수 있다. 그때는 계획부터 다시 실행한다.
- 호스트(`t3.small`) 한 대에는 태스크가 최대 2개 들어간다(ENI 3개 중 1개는 호스트용). 첫 태스크는 `primary`, 나머지는 거의 모두 `scale-out`에 배정되므로 오토 스케일링의 최대치는 6까지만 올린다. `scale-out` 최대 3대의 6자리 중 하나를 배포용으로 비워 두는 값이고, 코어에는 이 대수에서 계산한 `AIOPS_ECS_MAX_COUNT`로 전달된다. 그 이상이 필요하면 `modules/compute/workers.tf`의 호스트 최대 대수를 먼저 고쳐 수동 계획으로 적용한다. 콘솔에서 바꾼 최소 · 최대 대수는 다음 적용이 되돌린다.
- 빈자리가 적으면 배포가 새 태스크를 조금씩만 띄운다. 옛 태스크의 등록 해제 지연(따로 설정하지 않아 기본 300초)과 새 호스트의 기동을 거듭 기다리므로, 릴리스가 Terraform의 서비스 업데이트 대기 한도(기본 20분)를 넘어 실패로 끝날 수 있다(실측 아님). 이때도 ECS의 배포 자체는 계속 진행된다.
- 기동 실패 시 ECS 서비스 이벤트와 [WAS 로그](#was-로그-확인)를 확인한다. 실제 데이터와 토큰은 공유하지 않는다.

### WAS 호스트의 확장과 스팟

서비스는 호스트 그룹마다 하나씩 있는 ECS capacity provider로 태스크를 배치한다.

| 그룹 | 구매 방식 | 대수 | 배치 | 대수를 바꾸는 주체 |
| --- | --- | --- | --- | --- |
| `primary` | 온디맨드 | 1대 고정 | base 1, weight 1 | 없음 |
| `scale-out` | 스팟 | 0~3대 | weight 1000 | ECS 관리형 스케일링 |

- **확장**: 서비스의 원하는 태스크 수가 늘어 `scale-out`에 자리가 없으면 태스크가 `PROVISIONING`으로 기다리고, ECS가 호스트를 늘린 뒤 배치한다. 0대에서 시작할 때는 [한 번에 2대](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/cluster-auto-scaling.html)를 띄우며 수 분이 걸린다.
- **태스크 수**: Application Auto Scaling이 서비스의 평균 CPU 사용률 60%를 목표로 1~4개 사이에서 바꾼다. [배포 중에는 늘리기만 하고 줄이지 않는다](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/service-autoscaling-targettracking.html). 최대치에 닿은 채 부하가 이어지면 코어가 최대치를 6까지 올린다. 콘솔에서 직접 바꾼 태스크 수는 오토 스케일링이 다시 바꿀 수 있고, `TargetTracking-`으로 시작하는 CloudWatch 알람은 AWS가 관리하므로 고치거나 지우지 않는다.
- **최대치 되돌리기**: 코어는 최대치를 내리지 않고 Terraform은 변경을 무시하므로, 올라간 최대치는 운영자가 내린다. 실행 중인 태스크가 4개보다 많으면 4개로 줄어든다.

  ```bash
  aws application-autoscaling register-scalable-target --region ap-northeast-2 --service-namespace ecs --resource-id service/<name>-was/<name>-was --scalable-dimension ecs:service:DesiredCount --max-capacity 4
  ```

- **축소**: 태스크가 모두 빠진 `scale-out` 호스트만 ECS가 종료 보호를 풀고 내린다. 태스크가 없으면 0대로 돌아간다.
- **스팟 회수**: AWS가 2분 전에 알리면 ECS [관리형 드레이닝](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/managed-instance-draining.html)이 호스트를 `DRAINING`으로 바꾸고 대체 태스크를 요청한다. 종료 보호는 회수를 막지 못한다. ALB 등록 해제 지연(기본 300초)이 2분보다 길어 오래 걸리는 요청은 끊길 수 있다. 대체 태스크도 `scale-out`에 배정되면 새 호스트가 뜰 때까지 처리량이 줄어든다.
- **스팟 용량 부족**: Auto Scaling이 스팟 요청을 반복하고 태스크는 `PROVISIONING`에 머문다. 오래 자리를 얻지 못한 태스크는 중지되고 서비스가 새로 요청한다. 온디맨드로 대신 띄우지 않고, `scale-out` 몫의 태스크를 `primary`의 빈자리로 옮기지도 않는다. `primary`의 태스크는 계속 응답한다. ECS 서비스 이벤트와 `<name>-ecs-scale-out` 그룹의 활동 기록에서 원인을 확인한다.
- **배포**: 새 태스크가 `scale-out`에 배정되면 배포도 스팟 호스트를 기다린다. 태스크가 1개일 때 새 태스크가 `primary`에 남는지는 실제 AWS에서 확인하지 않았다. 첫 릴리스 때 [배포 후 확인](#배포-후-확인과-복구)의 태스크 조회 명령으로 확인한다. 유일한 태스크가 `<name>-was-scale-out`에 놓였으면 스팟 회수가 곧 서비스 중단이 될 수 있으므로 서비스를 재배포(`aws ecs update-service --force-new-deployment`)하고 다시 조회한다. 재배포가 태스크를 `primary`로 옮긴다는 보장은 없다.
- **배치 비율 변경**: capacity provider strategy를 바꾸면 weight만 고쳐도 Terraform이 서비스를 지우고 다시 만든다. 그동안 WAS가 중단되고 태스크 수는 1로 돌아간다. 서비스가 교체되면 오토 스케일링 대상과 정책도 함께 다시 만들어져 최대치는 4로 돌아가고, 코어의 최대치 권한은 새 대상에 맞춰 갱신된다. 계획에 `aws_ecs_service.app`의 교체가 보이면 중단 시간을 잡고 적용한다.
- **`primary` 호스트 장애**: Auto Scaling이 새 호스트를 띄울 때까지 그 태스크가 없다. 태스크가 1개뿐이면 서비스가 멈춘다.

첫 적용이 서비스 안정화를 기다리다 실패하고 태스크가 `PROVISIONING`이면 `primary` 호스트가 capacity provider에 연결됐는지 본다. 연결 전에 클러스터에 등록된 호스트는 [연결되지 않을 수 있다](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/asg-capacity-providers.html).

```bash
aws ecs describe-container-instances --region ap-northeast-2 --cluster <name>-was --container-instances $(aws ecs list-container-instances --region ap-northeast-2 --cluster <name>-was --query 'containerInstanceArns[]' --output text) --query 'containerInstances[].[ec2InstanceId,capacityProviderName,runningTasksCount]' --output table
```

`capacityProviderName`이 비어 있으면 그 EC2를 종료한다. Auto Scaling이 새 호스트를 띄우고, 새 호스트는 연결된 상태로 등록된다. 이 복구 절차는 실제 AWS에서 검증하지 않았다.

예전 구성(`launch_type = "EC2"`)으로 이미 떠 있는 환경에 적용하면 서비스가 교체되어 WAS가 중단된다. 먼저 등록된 호스트는 capacity provider에 제대로 연결되지 않을 수 있고, 기존 `scale-out` 온디맨드 호스트도 스팟으로 바뀌지 않고 남는다. [전체 삭제](#전체-삭제) 뒤 새로 적용하는 것을 권장한다(데이터 볼륨도 함께 지워지므로 그 절을 먼저 읽는다). 삭제할 수 없으면 적용 뒤 두 그룹의 기존 호스트를 교체한다. 이 전환은 실제 AWS에서 검증하지 않았다.

배포 키에는 기존 ECS · Auto Scaling 권한에 더해 아래 액션이 필요하다. 정책 원본은 저장소 밖에 있으므로 적용 전에 AWS 관리자가 추가한다.

- 조회(plan): `ecs:DescribeCapacityProviders`, `application-autoscaling:DescribeScalableTargets`, `application-autoscaling:DescribeScalingPolicies`, `application-autoscaling:ListTagsForResource`
- 적용(apply): `ecs:CreateCapacityProvider`, `ecs:UpdateCapacityProvider`, `ecs:DeleteCapacityProvider`, `ecs:PutClusterCapacityProviders`, `ecs:TagResource`, `ecs:UntagResource`, `autoscaling:CreateOrUpdateTags`, `autoscaling:DeleteTags`, `autoscaling:SetInstanceProtection`(그룹 삭제 때 종료 보호 해제)
- 적용(apply), WAS 태스크의 오토 스케일링: `application-autoscaling:RegisterScalableTarget`, `application-autoscaling:DeregisterScalableTarget`, `application-autoscaling:PutScalingPolicy`, `application-autoscaling:DeleteScalingPolicy`, `application-autoscaling:TagResource`, `application-autoscaling:UntagResource`, 그리고 정책이 만드는 [CloudWatch 알람](https://docs.aws.amazon.com/autoscaling/application/userguide/security_iam_id-based-policy-examples.html)의 `cloudwatch:DescribeAlarms`, `cloudwatch:PutMetricAlarm`, `cloudwatch:DeleteAlarms`

스팟 요청에는 서비스 연결 역할 `AWSServiceRoleForEC2Spot`이 필요하다. 계정에 없으면 [Auto Scaling의 서비스 연결 역할](https://docs.aws.amazon.com/autoscaling/ec2/userguide/autoscaling-service-linked-role.html)이 만들므로 이 역할을 위해 배포 키에 `iam:CreateServiceLinkedRole`을 더하지 않는다.

태스크의 오토 스케일링에는 서비스 연결 역할 `AWSServiceRoleForApplicationAutoScaling_ECSService`가 필요하다. 계정에 없으면 대상을 처음 등록할 때 AWS가 만들며, 이때는 [등록하는 쪽에 `iam:CreateServiceLinkedRole`이 있어야 한다](https://docs.aws.amazon.com/autoscaling/application/userguide/application-auto-scaling-service-linked-roles.html). AWS 관리자가 `aws iam create-service-linked-role --aws-service-name ecs.application-autoscaling.amazonaws.com`으로 미리 만들거나, 배포 키에 이 액션을 `iam:AWSServiceName`이 `ecs.application-autoscaling.amazonaws.com`인 조건으로 허용한다.

### 2단계 · jihodoo.shop HTTPS 전환

1. 현재 Terraform은 하나의 배포 계정에서 ALB, 서울 리전 ECR과 ACM, Route 53 퍼블릭 호스팅 영역을 관리하거나 조회한다. 이 계정에서 `jihodoo.shop` 인증서가 `ISSUED`이고 호스팅 영역의 네임서버가 가비아 위임과 일치하는지 확인한다. 기존 A 레코드는 자동으로 덮어쓰지 않는다.
2. `TFVARS_JSON`에서 `was_https_enabled`를 생략하거나 `true`로 지정해 main의 수동 계획을 실행한다. HTTPS 443 리스너와 HTTP 리다이렉트를 확인한다. `module.compute.aws_route53_record.was[0]`은 퍼블릭 영역에 생성되고 별칭 대상은 ALB의 DNS 이름과 ALB의 호스팅 영역 ID를 사용해야 한다. ACM 검증 CNAME과 가비아 네임서버는 유지한다.
3. 적용 후 `https://jihodoo.shop/healthz`를 확인한다. 검증 스크립트는 인증서 검사를 켠 채 DNS 반영을 고려해 최대 24회 재시도한다. HTTP로 상태 검사 경로에 보내는 GET은 배포 후 확인(`scripts/verify.py`)이 ALB 주소로 쓰므로 301로 바꾸지 않고 그대로 WAS에 전달한다. 그 밖의 HTTP 요청은 고정 도메인으로 301 응답을 반환한다.
4. 전환에 문제가 생기면 인증서를 지우지 않고 `was_https_enabled`만 false로 되돌린 계획을 검토한다. 이때 HTTPS와 관리 대상 A Alias가 제거되어 외부 서비스 접근이 중단된다. ECS와 HTTP 상태 점검은 유지된다.

## 웹 정적 호스팅 (CloudFront)

`web_bucket_name`을 지정하면 `modules/web`이 기존 S3 버킷의 웹 번들을 `www.jihodoo.shop`으로 서비스한다. 기본값 null에서는 CloudFront, 버킷 정책, Route 53 레코드와 관련 조회를 모두 건너뛴다. 웹 번들은 API를 같은 출처의 `/api/v1/...`로만 호출하고 WAS는 CORS를 열지 않으므로 CloudFront가 `/api/*` 요청을 API 도메인으로 전달한다.

| 변수 | 기본값 | 설명 |
|---|---|---|
| `web_bucket_name` | `null` | 웹 번들이 있는 기존 S3 버킷. Terraform은 버킷을 만들지 않는다. |
| `web_domain` | `www.jihodoo.shop` | CloudFront 별칭과 Route 53 A · AAAA 별칭 이름 |
| `web_certificate_domain` | `jihodoo.shop` | 인증서 조회에 쓰는 ACM 인증서의 대표 도메인 |
| `web_zone_name` | `jihodoo.shop` | `web_domain`을 포함한 퍼블릭 호스팅 영역 |
| `web_api_origin_domain` | `api.jihodoo.shop` | `/api/*`를 전달할 HTTPS 오리진 |

### 사전 준비

1. 배포 계정의 **버지니아 북부(us-east-1)** ACM에 대표 도메인이 `web_certificate_domain`과 일치하고 `web_domain`을 포함하는(와일드카드 가능) 인증서를 발급해 `ISSUED` 상태로 만든다. CloudFront는 다른 리전의 인증서를 쓰지 못하므로 서울 인증서로는 대체할 수 없다.
2. 웹 번들 버킷을 미리 만든다. Terraform은 이 버킷에 CloudFront OAC의 `s3:GetObject`만 허용하는 버킷 정책을 붙이며 기존 버킷 정책은 이 정책으로 교체된다. 퍼블릭 접근 차단은 켠 채로 둔다.
3. CloudFront는 IPv6를 켜므로 `web_domain`에 A와 AAAA 별칭을 함께 만든다. 같은 이름의 기존 A 또는 AAAA 레코드가 있으면 덮어쓰지 않고 실패하므로 먼저 정리한다.
4. 버킷이 고객 관리 KMS 키(SSE-KMS)로 암호화돼 있으면 키 정책에 서비스 주체 `cloudfront.amazonaws.com`의 `kms:Decrypt`를 이 배포 ARN 조건으로 허용해야 한다. 없으면 객체 요청이 403으로 실패한다.
5. us-east-1 provider는 웹을 꺼 둔 상태에서도 매 plan마다 구성되어 us-east-1에서도 자격 증명과 계정을 확인한다. 실행 역할이나 조직 정책(SCP)이 리전을 제한하면 웹을 쓰지 않는 배포도 실패할 수 있으므로 us-east-1 호출을 허용한다.
6. `web_api_origin_domain`은 실제 WAS가 HTTPS로 응답하는 도메인과 맞아야 한다. 현재 Compute는 WAS를 `jihodoo.shop`으로 공개하므로 `api.jihodoo.shop`이 준비되기 전에는 이 값을 실제 WAS 도메인으로 지정한다.

기본 동작은 원본의 Cache-Control을 따르는 관리형 캐시 정책을 쓰고, 확장자가 없는 경로는 CloudFront Function이 `/index.html`로 바꾼다. `/api/*`는 캐시하지 않고 Host를 제외한 뷰어 헤더·쿠키·쿼리를 그대로 전달한다. 배포 후 `terraform -chdir=env output web`으로 배포 ID와 CloudFront 도메인을 확인한다.

### Terraform 실행 역할에 추가할 권한

권한 정책은 이 저장소 밖에서 관리한다. 웹 배포를 켜기 전에 AWS 관리자가 아래 액션을 검토해 추가한다. Route 53 조회 권한은 Compute HTTPS 전환에서 이미 필요하다.

- 조회(plan): `cloudfront:GetDistribution`, `cloudfront:ListTagsForResource`, `cloudfront:GetOriginAccessControl`, `cloudfront:DescribeFunction`, `cloudfront:GetFunction`, `cloudfront:ListCachePolicies`, `cloudfront:GetCachePolicy`, `cloudfront:ListOriginRequestPolicies`, `cloudfront:GetOriginRequestPolicy`, us-east-1의 `acm:ListCertificates`, `acm:DescribeCertificate`, `acm:ListTagsForCertificate`, 웹 버킷의 `s3:ListBucket`, `s3:GetBucketLocation`, `s3:GetBucketPolicy`, `route53:ListHostedZones`, `route53:GetHostedZone`, `route53:ListResourceRecordSets`, `route53:GetChange`
- 적용(apply): `cloudfront:CreateDistribution`, `cloudfront:UpdateDistribution`, `cloudfront:DeleteDistribution`, `cloudfront:TagResource`, `cloudfront:UntagResource`, `cloudfront:CreateOriginAccessControl`, `cloudfront:UpdateOriginAccessControl`, `cloudfront:DeleteOriginAccessControl`, `cloudfront:CreateFunction`, `cloudfront:UpdateFunction`, `cloudfront:PublishFunction`, `cloudfront:DeleteFunction`, 웹 버킷의 `s3:PutBucketPolicy`, `s3:DeleteBucketPolicy`, 해당 호스팅 영역의 `route53:ChangeResourceRecordSets`

## 배포 후 확인과 복구

Terraform 적용이 성공하면 `scripts/verify.py`에서 현재 서비스의 PRIMARY 배포가 완료됐는지, 실행 중인 태스크가 1개 이상인지, 리비전이 기대값과 일치하는지 검사한다. 배포가 완료된 뒤 오토 스케일링이 늘린 태스크가 아직 대기 중이어도 통과한다. 배포가 완료로 표시되기 전에 확장이 시작돼 늘어난 태스크가 호스트를 5분 넘게 기다리면 여전히 검증이 실패할 수 있다. ALB에는 상태 검사 경로로 최대 6회 요청하며, 요청당 8초의 제한과 재시도 간격 5초를 둔다. HTTP 200만 통과한다. WAS를 비활성화한 인프라 전용 실행에서는 생략한다.

이 검사는 태스크가 놓인 호스트 그룹과 가용 영역을 보지 않는다. 적용 뒤 아래 명령으로 태스크가 어느 capacity provider에 놓였는지 확인한다. `<name>`은 Terraform 변수 `name`의 값이다. 태스크가 1개면 `<name>-was-primary`에 놓이는 것을 의도했지만 실제 AWS에서 확인하지 않았다. `<name>-was-scale-out`이면 [WAS 호스트의 확장과 스팟](#was-호스트의-확장과-스팟)의 배포 항목을 따른다.

```bash
aws ecs describe-tasks --region ap-northeast-2 --cluster <name>-was --tasks $(aws ecs list-tasks --region ap-northeast-2 --cluster <name>-was --service-name <name>-was --query 'taskArns[]' --output text) --query 'tasks[].[capacityProviderName,availabilityZone,lastStatus]' --output table
```

- **ECS 배포 도중 실패** 시 기존 배포 회로 차단기가 직전 완료 버전으로 복구를 시도한다. 최초 배포에는 돌아갈 완료 버전이 없을 수 있다. ECS 서비스 이벤트, 중지된 태스크 사유와 대상 그룹 상태를 확인한다. 이전 버전이 정상 응답해도 목표 리비전과 다르면 검사를 실패시킨다.
- **배포 완료 후 HTTP 검사 실패** 시 워크플로는 실패로 끝난다. 이 검사만으로 자동 복구가 실행되지는 않는다. ALB, 상태 검사 경로, DB 의존성, [WAS 로그](#was-로그-확인)를 확인한다.
- **이전 버전 복원** 시 정상 작동했던 태그와 다이제스트가 ECR에 남아 있는지 확인하고 그 두 값을 복원하는 PR을 만든다. 첫 릴리스를 단순 취소해 null로 만들면 런타임을 제거하는 계획이 될 수 있다. 병합 후 `apply`를 끈 수동 실행에서 계획을 확인하고 적용한다.

배포 시나리오를 실제 AWS에서 검증할 때는 테스트용 환경에서 정상 릴리스, 의도한 상태 검사 실패, 이전 버전 복구, Git과 실제 배포 버전 일치 순서로 결과를 남긴다.
