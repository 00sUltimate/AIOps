# PostgreSQL HA와 프록시 이중화 (#24)

`env/postgres_ha.tf`의 `postgres_ha` 기본값은 `null`이다. 활성화하면 독립 클러스터가 생긴다. 기존 `module.storage`의 EC2, EBS, 데이터, 접속 주소는 유지된다. 기존 데이터 이전과 WAS 전환은 별도 작업이다.

```text
WAS → 사설 NLB TCP 6432 ┬→ AZ A  PgBouncer → 로컬 HAProxy ─┐
                        └→ AZ B  PgBouncer → 로컬 HAProxy ─┴→ 현재 Primary TCP 5432
                                                             ↕ 스트리밍 복제
                                                         Replica 2대
```

## 연결과 장애 처리

- 두 데이터 서브넷에 프록시 전용 ASG를 하나씩 두고 각각 EC2 한 대를 유지한다. 두 PgBouncer가 동시에 연결을 받는다. 각 풀은 독립적이며 `app`과 `tripadvisor` 조합에 서버 연결을 최대 20개씩 사용한다. 기존 세션은 다른 프록시로 이전되지 않는다.
- 프록시는 전용 EC2 인터페이스 엔드포인트로 15초마다 실행 중인 DB ASG 멤버의 사설 IP를 조회한다. ASG 태그와 DB 보안 그룹을 함께 필터링한다. HAProxy의 로컬 관리 소켓으로 교체된 대상만 변경한다. EC2 API 요청이 실패해도 기존 주소에 대한 역할 검사는 계속한다.
- HAProxy는 각 DB의 [Patroni 리더 상태](https://patroni.github.io/latest/rest_api.html)를 HTTP 8008 `/primary`로 검사한다. 리더가 한 대일 때만 로컬 15432에서 새 DB 연결을 전달하고, 역할을 잃은 대상의 기존 서버 연결을 닫는다. 이 경로에는 읽기 전용 풀이나 SQL 분류 기능이 없다.
- NLB는 교차 영역 분산을 사용하고 TCP 6432 서비스와 별도로 각 프록시의 HTTP 8404 `/ready`를 검사한다. 로컬 PgBouncer가 TCP 연결을 받고 리더가 한 대인 경우에만 200을 반환한다. [모든 대상이 비정상인 경우에도 NLB가 연결을 보낼 수 있다](https://docs.aws.amazon.com/elasticloadbalancing/latest/network/target-group-health-checks.html). HAProxy에서도 리더 수를 확인한다. 이 검사는 SQL 인증이나 커밋 성공을 보장하지 않는다.
- DB ASG는 세 대를 유지한다. Patroni가 외부 etcd v3로 리더를 선출한다. 한 대의 동기 복제 확인을 요구하므로 동기 복제본이 없으면 커밋이 대기할 수 있다. DB 두 대가 있는 AZ 전체가 중단되면 쓰기 가용성을 보장하지 않는다.
- 리더 선출 중 프록시 두 대가 동시에 교체되지 않도록 ASG는 EC2 상태를 사용한다. 프로세스 장애는 systemd가 재시작한다. 전환 중에는 애플리케이션에서 재접속과 커밋 여부 확인이 필요하다. 네트워크 분리 시 기존 리더의 강제 격리도 운영 전에 별도로 검증한다.

## 사전 준비

1. 프로젝트 계정의 x86_64 Linux EBS AMI 두 개에 cloud-init, systemd, Python 3 및 boto3를 준비한다. 배포판 기본 DB와 프록시 서비스는 비활성화한다.
   - DB AMI는 30 GiB 이하의 루트 볼륨, psycopg2, Patroni(etcd3 지원), PostgreSQL 16(`/usr/lib/postgresql/16/bin`), OS 계정 및 그룹 `postgres`가 필요하다. `/var/lib/postgresql/patroni`는 비워 둔다.
   - 프록시 AMI는 HAProxy 2.8(`/usr/sbin/haproxy`), PgBouncer 1.22, OS 계정 및 그룹 `haproxy`, `pgbouncer`가 필요하다.
2. 같은 VPC에서 독립적으로 운영되는 etcd v3 3대와 전용 보안 그룹을 준비한다. 각 서버는 TCP 2379에서 mTLS를 지원하고 사설 주소를 광고해야 한다. 클러스터별로 고유한 `name`을 사용한다. 기존 DCS 키는 유지한다.
3. 같은 계정 및 리전의 Secrets Manager에 AWS 관리형 키로 암호화한 서로 다른 JSON 보안 암호 두 개를 준비한다. 전용 인터페이스 엔드포인트와 노드별 IAM 역할을 통해 각자 필요한 값만 읽는다. 비밀 값은 tfvars나 AMI에 넣지 않는다.

| 보안 암호 | JSON 키 | 내용 |
|---|---|---|
| DB | `postgres_password`, `replication_password`, `api_password`, `app_password` | 서로 다른 24~128자 무작위 문자열. 영숫자와 `_+=./@-` 허용 |
| DB | `etcd_ca`, `etcd_cert`, `etcd_key` | etcd CA와 클라이언트 인증서 및 개인 키 PEM |
| DB | `server_cert`, `server_key` | PostgreSQL TLS 인증서 체인과 개인 키 PEM |
| 프록시 | `app_password`, `postgres_ca` | DB의 앱 암호와 동일한 값, PostgreSQL 인증서 검증용 전용 CA PEM |
| 프록시 | `server_cert`, `server_key` | 앱 접속용 PgBouncer TLS 인증서 체인과 개인 키 PEM |

최초 리더가 `tripadvisor` DB와 소유자 `app`을 만든다. 비밀번호 변경 시 DB 역할과 두 보안 암호를 함께 갱신하고 프록시 한 대씩 다시 연결한다. PgBouncer는 PostgreSQL 인증서의 CA를 검증한다. 앱에서는 프록시 인증서를 검증할 수 있도록 신뢰 체인과 접속 이름을 설정한다.

## 설정 예시

`env/terraform.tfvars`에 실제 값을 지정한다. 기존 `storage_ami_ids`는 변경하지 않는다.

```hcl
postgres_ha = {
  ami_id                 = "ami-0123456789abcdef0"
  proxy_ami_id           = "ami-0123456789abcdef1"
  etcd_hosts             = ["dcs1.internal", "dcs2.internal", "dcs3.internal"]
  etcd_security_group_id = "sg-0123456789abcdef0"
  secret_arn             = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:pg-ha-abcdef"
  proxy_secret_arn       = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:pool-abcdef"
}
```

plan에서 기존 리소스 교체 및 삭제 여부를 확인한다. 활성화하면 EC2 5대, EBS, 내부 NLB와 두 AZ의 EC2·Secrets Manager 인터페이스 엔드포인트에 비용이 발생한다. 종료 시 DB 루트 볼륨은 보존하고 프록시 루트 볼륨은 삭제한다. 이전 DB 디스크는 복구 요건을 확인한 후 정리한다. 백업과 시점 복구는 별도 작업이다. Launch Template 갱신은 새 노드부터 반영되므로 기존 노드는 복제 상태를 확인하며 한 번에 한 대씩 교체한다.

## 배포 후 확인

1. `terraform -chdir=env output -json postgres_ha`에서 ASG 이름, 대상 그룹 ARN, PgBouncer 주소를 확인한다. DB 세 대, 프록시 두 대, NLB 정상 대상 두 대가 기대값이다.
2. DB에서 `patronictl -c /run/postgres-ha/patroni.json list`로 리더 한 대와 스트리밍 복제본 두 대를 확인한다. 앱에서 NLB 6432로 TLS 접속해 `SELECT inet_server_addr(), pg_is_in_recovery();` 결과와 시험 데이터 복제를 확인한다.
3. 격리된 환경에서 프록시 한 대를 중단하고 같은 주소로 재접속해 쓰기를 검증한다. 복구 후 다른 프록시도 같은 방법으로 검증한다. 이어서 DB 리더를 전환하고 양쪽 프록시가 같은 새 리더로 연결하는지 확인한다.
4. 프록시에서는 `journalctl -u aiops-pool -u aiops-haproxy -u aiops-discovery`, DB에서는 `journalctl -u aiops-patroni`로 상태를 확인한다.

Terraform 모의 테스트는 ASG 배치, 대상 그룹, 프록시와 DB 간 권한 분리, 부팅 구성을 검사한다. 로컬 Docker 검증은 단일 테스트 etcd, 모의 EC2 주소 조회 및 테스트 인증 정보를 사용한다. 실제 AWS 네트워크와 인스턴스 교체는 별도로 검증해야 한다.
