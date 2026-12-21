# PostgreSQL HA 구성 (#24)

`env/postgres_ha.tf`의 `postgres_ha`는 기본값이 `null`이다. 활성화하면 새 클러스터가 생긴다. 기존 `module.storage`의 EC2, EBS, 데이터, 접속 주소는 그대로 유지된다. 기존 데이터 이전이나 WAS 연결 변경은 별도 작업이다.

```text
App SG → internal NLB TCP 6432 → 현재 리더의 PgBouncer → localhost PostgreSQL 5432
                │
                └→ 각 노드의 Patroni HTTP 8008 /primary
ASG (3대, 데이터 서브넷 2개) → 각 노드가 외부 etcd v3에 mTLS로 접속
```

- ASG의 최소, 희망, 최대 용량은 모두 3이다. EC2 장애 시 인스턴스를 교체한다. 부하 기반 증감 및 자동 인스턴스 갱신은 비활성 상태다. Launch Template 변경은 새 인스턴스부터 적용된다.
- Patroni가 인스턴스 ID를 멤버 이름으로 사용하고 리더를 선출한다. 동기 복제본 한 대의 확인을 요구하므로 정상 동기 복제본이 없으면 커밋이 대기할 수 있다. 두 AZ 중 노드 두 대가 속한 AZ 전체가 중단되면 쓰기 가용성을 보장하지 않는다.
- NLB는 두 AZ를 가로질러 리더로 연결한다. [모든 대상이 비정상일 때 NLB가 전체 대상으로 전송할 수 있어](https://docs.aws.amazon.com/elasticloadbalancing/latest/network/target-group-health-checks.html) 각 노드에서도 2초마다 [Patroni의 리더 상태](https://patroni.github.io/latest/rest_api.html)를 확인하고 리더에서만 PgBouncer를 실행한다. ASG 교체 판단에는 EC2 상태만 사용한다. NLB의 리더 검사는 풀의 SQL 처리 성공까지 보증하지 않는다.
- 전환 중 기존 세션과 트랜잭션은 끊길 수 있다. 애플리케이션은 재접속하고 커밋 여부를 확인해야 한다. 리더 상태 검사는 강제 격리(fencing) 수단이 아니다. 네트워크 분리 상황은 운영 전 별도로 검증한다.

## 사전 준비

1. 프로젝트 계정의 x86_64 Linux EBS AMI를 준비한다. 루트 볼륨은 30 GiB 이하여야 한다. cloud-init, systemd, curl, Python 3 및 boto3·psycopg2, Patroni(etcd3 지원), PostgreSQL 16(`/usr/lib/postgresql/16/bin`), PgBouncer와 전용 OS 사용자 및 그룹 `postgres`, `pgbouncer`가 필요하다. 기본 PostgreSQL, Patroni, PgBouncer 서비스는 비활성화한다. 데이터 경로 `/var/lib/postgresql/patroni`는 비워 둔다.
2. 두 데이터 서브넷에서 사설망으로 접근할 수 있는 같은 VPC의 독립 etcd v3 3대와 전용 보안 그룹을 준비한다. 각 서버는 2379에서 클라이언트 인증서를 검증하고 접근 가능한 사설 주소를 광고해야 한다. 이 모듈은 etcd SG에 DB 노드의 2379 접근만 추가한다. 클러스터마다 고유한 `name`을 사용한다. 기존 DCS 키를 초기화하거나 다른 클러스터와 공유하면 안 된다.
3. 동일 계정 및 리전의 Secrets Manager에 AWS 관리형 키로 암호화한 JSON 보안 암호 한 개를 준비한다. 비밀 값은 tfvars와 AMI에 넣지 않는다. EC2가 전용 인터페이스 엔드포인트를 통해 부팅 시 읽고 `/run/postgres-ha`에 사용자별 권한으로 기록한다.

| JSON 키 | 내용 |
|---|---|
| `postgres_password`, `replication_password`, `api_password`, `app_password` | 각기 다른 24~128자 무작위 문자열. 영숫자와 `_+=./@-` 허용 |
| `etcd_ca`, `etcd_cert`, `etcd_key` | etcd CA, 클라이언트 인증서와 개인 키의 PEM 본문 |
| `server_cert`, `server_key` | PostgreSQL과 PgBouncer의 TLS 인증서 체인 및 개인 키 PEM 본문 |

최초 리더가 `tripadvisor` DB와 소유자 `app`을 생성한다. 비밀번호를 회전할 때는 DB 역할과 보안 암호를 함께 갱신한다. 부팅 설정 변경만으로 기존 DB 계정의 비밀번호는 바뀌지 않는다.

## 설정 예시

`env/terraform.tfvars`에 실제 식별자를 지정한다. 기존 `storage_ami_ids` 값은 변경하지 않는다.

```hcl
postgres_ha = {
  ami_id                 = "ami-0123456789abcdef0"
  etcd_hosts             = ["dcs1.internal", "dcs2.internal", "dcs3.internal"]
  etcd_security_group_id = "sg-0123456789abcdef0"
  secret_arn             = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:pg-ha-abcdef"
}
```

프로젝트의 배포 절차에 따라 plan에서 기존 리소스 교체·삭제가 없는지 확인한다. EC2 3대, 30 GiB gp3 볼륨 3개, 내부 NLB, Secrets Manager 인터페이스 엔드포인트 등에 비용이 발생한다. 인스턴스 종료 후에도 암호화된 루트 디스크를 보존한다. ASG는 새 디스크를 사용해 복제본을 재구축한다. 이전 볼륨은 복구 요건을 확인한 후 별도로 정리한다. 백업 및 시점 복구는 별도로 준비한다.

## 배포 후 검증

1. `terraform -chdir=env output -json postgres_ha`로 ASG, 대상 그룹 ARN과 PgBouncer 주소를 확인한다. 운영용 접근 경로에서 `patronictl -c /run/postgres-ha/patroni.json list`로 리더 1대와 스트리밍 복제본 2대를 확인한다. ASG 정상 3대, NLB 정상 대상 1대가 기대값이다.
2. 앱 보안 그룹에서 출력된 주소의 TCP 6432로 TLS 접속한다. 클라이언트가 서버 인증서를 신뢰하도록 구성한다. `SELECT pg_is_in_recovery();` 결과가 false인지 확인하고 시험 데이터의 쓰기와 두 복제본의 반영 여부를 확인한다.
3. 격리된 검증 환경에서 계획된 리더 전환과 리더 중단을 각각 시험한다. 같은 NLB 주소로 재접속해 기존 데이터 조회와 신규 쓰기, 이전 리더의 PgBouncer 종료, 교체 노드의 복제 재합류를 확인한다. 문제가 생기면 각 노드의 `journalctl -u aiops-patroni -u aiops-writer`와 etcd 접근 상태를 확인한다.

## 개발 검증 범위

- `terraform -chdir=env test`는 AWS 모의 공급자로 기존 단일 DB와의 분리, 3대 ASG, 리더 상태 검사, 네트워크 경로, 디스크 및 부팅 설정을 검사한다.
- 로컬 Docker에서 PostgreSQL 16, Patroni 3.2.2, PgBouncer 1.22, 단일 테스트 etcd를 실행했다. EC2 메타데이터와 Secrets Manager 응답은 테스트 값으로 대체했다. 쓰기와 양쪽 복제, 리더 강제 종료 후 자동 승격, 새 노드의 복제 합류, 계획된 전환 후 이전 리더의 6432 포트 차단을 확인했다.
- AWS ASG 교체, NLB 경유 재접속, 실제 AMI의 cloud-init·systemd 기동, 외부 etcd 과반수 장애는 로컬 시험 범위 밖이다.
