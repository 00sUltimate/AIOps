# 데이터 계층 단기 통합 테스트

같은 가용 영역의 앱 서브넷과 데이터 서브넷에 각각 테스트용 EC2 한 대를 만든다. `env`와 분리된 로컬 Terraform 상태를 사용한다. 테스트에는 실제 사용자 데이터를 넣지 않는다.

```text
인터넷 ── 기존 NAT ── 앱 서브넷                  데이터 서브넷 (인터넷 경로 없음)
                     빌드·접속 확인용 EC2          DB 테스트용 EC2
                     이미지 파일 제공  ◀── 8088 ── 이미지 받기
                     pg_isready      ── 6432 ──▶ Nginx ── PgBouncer ─┐
                                     ── 5432 ──▶ Nginx ─────────────┴─ PostgreSQL → replica
                     redis-cli       ── 6379 ──▶ Nginx ── Redis
                                                 MongoDB (단일 멤버, 호스트 내부)
```

- 앱 호스트가 DockerSource의 이미지 다섯 개를 빌드한다. 데이터 호스트는 상대 호스트의 사설 IP에서만 이미지 묶음을 받는다. HTTP로 전달하고 SHA-256으로 전송 오류를 검사한다. 동일한 경로로 체크섬을 받으므로 출처 인증을 보장하지 않는다.
- 앱에서 두 PostgreSQL 접속 포트의 응답과 Redis의 미인증 요청 거부를 확인한다. 데이터 호스트 안에서 일회성 비밀번호를 생성하고 프록시를 통한 SQL 쓰기와 직결 읽기, 대기 서버 복제, Redis 저장·조회·만료 시간, MongoDB 기본 노드 선출과 문서 저장·조회를 검사한다.
- 실제 WAS 기동, 다중 호스트 장애 전환, 재시작 후 복원은 별도 검증이 필요하다. 각 DB의 볼륨은 인스턴스 종료 시 사라진다.

## 실행 전

서울 리전에 `env`의 네트워크가 있어야 한다. 기본 가용 영역 ID는 `apne2-az1`이다. 두 서브넷에서 호스트 번호 220이 비어 있고 다른 테스트가 실행 중이지 않은지 확인한다. 중지된 NAT를 시작했다면 테스트가 끝나는 즉시 원래 상태로 돌린다. EC2 두 대(t3.medium)와 gp3 두 개(각 30 GiB), NAT 사용 비용이 발생한다.

## 실행 순서

Terraform 1.9.8, Git, AWS CLI와 대상 계정의 임시 자격 증명을 준비한다. 아래 명령은 이 폴더를 기준으로 한다. 상위 작업 폴더에 `AIOps`와 `DockerSource`가 나란히 있어야 한다. `terraform.tfvars`에 `account_id`와 `vpc_id`를 따옴표로 감싼 문자열로 지정한다.

```bash
terraform init -lockfile=readonly
git -C ../../../DockerSource -c core.autocrlf=false archive --format=tar.gz \
  --output=../AIOps/examples/data-smoke/.terraform/source.tar.gz \
  14275fde1d58c363a0cb4c2193a7d392acafc3b1 postgres pgbouncer redis mongodb nginx
terraform validate
terraform test
terraform plan -out=smoke.tfplan
```

생성 대상이 테스트 EC2 두 대와 보안 그룹 두 개뿐인지 확인한다. 기존 NAT를 실행한 뒤 다음을 수행한다.

```bash
terraform apply smoke.tfplan
terraform output instances
aws ec2 get-console-output --region ap-northeast-2 --instance-id "$INSTANCE_ID" \
  --latest --query Output --output text | grep 'AIOPS '
```

각 호스트의 ID를 `INSTANCE_ID`에 넣어 콘솔을 확인한다. 출력이 늦게 반영될 수 있다. 두 호스트에서 각각 `AIOPS PASS app`, `AIOPS PASS data`가 보여야 성공이다. `FAIL`이 보이거나 15분 안에 완료되지 않으면 실패한 단계를 기록하고 정리한다.

## 정리

성공 여부에 관계없이 **이 디렉터리에서만** 다음을 실행한다. 삭제 대상이 이번 테스트 자원인지 확인하고 적용한다.

```bash
terraform plan -destroy -out=cleanup.tfplan
terraform apply cleanup.tfplan
terraform state list
```

기존 NAT를 테스트 목적으로 시작했다면 중지한다. EC2 종료와 연결된 디스크 삭제, 보안 그룹 삭제를 AWS에서도 확인한다. 시작 스크립트는 20분 후 종료를 예약하지만 부팅 오류가 나면 예약되지 않을 수 있다. 보안 그룹도 별도 정리가 필요하다. 정리가 끝날 때까지 로컬 상태 파일을 보관한다.
