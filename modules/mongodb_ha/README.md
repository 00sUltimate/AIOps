# MongoDB 로그 저장소의 단일 AZ 장애 훈련 (#28)

기본값은 `mongodb_ha = null`이다. 활성화하면 기존 VPC의 기본 AZ 데이터 서브넷 한 곳에만 리소스를 만든다. 기존 PostgreSQL, Redis, WAS 태스크와 Prometheus 설정을 바꾸지 않는다.

```text
MongoDB 드라이버 ── 사설 DNS 세 곳으로 rs0 탐색 ── 현재 Primary에 쓰기
                                │
기본 데이터 서브넷 · 전용 ASG 1개 · t3.small 3대 고정
  node-1 ── 사설 ENI 1 ── 암호화 gp3 20 GiB 1
  node-2 ── 사설 ENI 2 ── 암호화 gp3 20 GiB 2
  node-3 ── 사설 ENI 3 ── 암호화 gp3 20 GiB 3
```

각 호스트에 mongod, MongoDB Exporter, Node Exporter를 실행한다. 멤버 3개는 모두 데이터를 저장하고 투표한다. 정상 상태는 Primary 1대와 Secondary 2대다. EC2 한 대를 잃으면 남은 두 멤버가 과반을 유지한다. ASG는 EC2만 교체하고, MongoDB가 선출과 복제를 수행한다. 별도 프록시와 Arbiter는 없다. 두 멤버 또는 AZ 전체가 중단되면 과반 쓰기를 보장할 수 없다.

## 배포 준비

- 소유 계정의 x86_64 EBS 기반 Amazon Linux 2023 AMI에 AVX 지원 MongoDB 7.0의 `/usr/bin/mongod`, `/usr/bin/mongosh`, `mongod` 사용자와 그룹을 준비한다. 패키지 기본 mongod 서비스는 꺼 둔다. `cloud-init`, `systemd-networkd`, `amazon-ec2-net-utils`, `/usr/bin/python3`의 boto3, util-linux, diffutils의 cmp, xfsprogs가 필요하다. 부팅 중 인터넷을 사용하지 않는다.
- `/usr/local/bin/mongodb_exporter`와 `node_exporter.service`를 포함한다. [DockerSource](https://github.com/00sUltimate/DockerSource/blob/main/exporters/mongodb/compose.yaml)의 Percona MongoDB Exporter 0.55.0과 동일한 직접 연결 및 수집기를 사용한다. 기존 컨테이너 초기화 스크립트와 동시에 실행하지 않는다.
- 동일 리전의 Secrets Manager에 AWS 관리 키로 암호화한 JSON 시크릿을 만든다. `admin`, `monitor`, `logger`는 서로 다른 24~128자의 임의 문자열로 설정한다. 영문, 숫자, 밑줄, 하이픈을 사용한다. `keyfile`은 모든 멤버가 공유하는 줄바꿈 없는 Base64 문자열로 준비한다. 예를 들어 무작위 512바이트를 Base64로 인코딩한다. 로그와 Terraform에는 원문을 남기지 않는다.
- 최초 계정 설정은 [MongoDB localhost 예외](https://www.mongodb.com/docs/v7.0/core/localhost-exception/)를 이용한다. 이후에는 기존 계정과 권한을 확인한다. 비밀번호를 시크릿에서 변경하는 것만으로 DB 계정이 변경되지는 않는다. `logger` 비밀번호만 애플리케이션에 별도 제공한다.
- 기존 기본 데이터 서브넷에 기본 NIC 3개, 고정 ENI 3개 및 인터페이스 엔드포인트 2개를 위한 여유 주소가 필요하다. EC2, 루트 디스크, 데이터 EBS 총 60GiB, 사설 Route 53 영역 및 EC2·Secrets Manager 인터페이스 엔드포인트 비용이 발생한다. 계정과 리전에서 이미 사용하는 사설 DNS 영역 및 ASG 이름과 충돌하지 않는지 확인한다.

로컬 tfvars에서 준비한 AMI ID와 시크릿 ARN을 지정한다. 예시 값은 실제 계정의 값으로 교체한다.

```hcl
mongodb_ha = {
  ami_id     = "ami-0123456789abcdef0"
  secret_arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:mongodb-abcdef"
}
```

격리된 모의 환경에서 계획을 검토해 기존 리소스 교체가 없는지 확인한다. 배포 이후 `terraform -chdir=env output -json mongodb_ha`로 멤버와 데이터 볼륨의 순서를 확인한다. 시작 템플릿 변경은 기존 호스트를 일괄 교체하지 않는다.

## 최초 기동과 교체

1. 준비 서비스가 IMDSv2로 인스턴스 ID를 얻는다. 장치 번호 1에 연결할 빈 ENI를 하나 확보하고 AWS에서 연결 상태와 주소를 다시 확인한다. 경합하면 재시도한다.
2. 해당 ENI와 짝을 이룬 볼륨만 연결한다. 이전 인스턴스가 소유 중이면 기다린다. [Nitro NVMe 일련번호](https://docs.aws.amazon.com/ebs/latest/userguide/identify-nvme-ebs-device.html)와 EBS ID를 대조한다. 장치 순서에 의존하지 않는다.
3. 기존 XFS는 그대로 마운트하고 멤버 이름 표식을 확인한다. 시그니처가 없고 디스크 전체가 0인 경우에만 새 XFS를 만든다. 최초 20GiB 검사에는 수 분이 걸릴 수 있다. 손상 의심, 소유자 불일치, 검사 실패 시 기동을 중단한다. 데이터 경로는 `/srv/mongodb-ha/db`다.
4. 세 노드가 모두 초기화되지 않았음을 확인한 첫 주소만 rs0 구성을 제안한다. 선출된 Primary가 로컬에서 최초 관리자와 역할을 생성한다. 매번 구성원과 역할을 확인하며 기존 세트를 강제로 재구성하지 않는다.
5. 호스트가 종료되면 루트 디스크만 폐기한다. ASG가 새로 생성한 인스턴스가 기존 ENI와 데이터 EBS를 확보한 뒤 동일 주소로 복귀한다. 프로세스만 종료되면 systemd가 재시작한다. 기존 구성과 oplog 범위 내에서 따라잡을 수 있는 데이터는 자동으로 동기화된다. 너무 오래 이탈한 멤버의 재동기화는 별도 복구 작업이다.

## 애플리케이션과 관측

세 시드를 모두 전달한다. 사용자 이름은 `logger`이며 비밀번호는 드라이버의 인증 설정으로 별도 주입한다. 이 계정은 `logs.events`에 대한 insert 권한만 가진다. 다음은 기본 이름 `aiops`를 쓸 때의 연결 예시다.

```text
mongodb://node-1.aiops-mongodb.internal:27017,node-2.aiops-mongodb.internal:27017,node-3.aiops-mongodb.internal:27017/logs?replicaSet=rs0&authSource=admin&w=majority&retryWrites=true
```

- 기본 읽기 대상은 Primary다. 드라이버에 쓰기 제한 시간과 재시도 예산을 설정한다. [과반 쓰기](https://www.mongodb.com/docs/manual/reference/write-concern/)가 시간 초과되면 실제 반영 여부가 불확실할 수 있다. 재시도 시 안정적인 이벤트 ID를 사용한다.
- 앱 SG와 멤버 SG에만 TCP 27017을 연다. 모니터링 활성화 시 모니터링 SG에만 MongoDB Exporter 9216, Node Exporter 9100을 연다. 출력의 `mongodb_exporters`, `node_exporters`를 각각 Prometheus 수집 대상으로 등록한다.
- 정상 EC2 수가 3대 미만으로 2분 지속되거나 Primary 수가 1이 아닌 상태가 1분 지속되면 점검한다. Secondary 복제 지연, oplog 보존 범위, 디스크 사용률 80% 초과와 수집 누락도 감시한다. EC2 상태만으로 복제 완료 여부를 판단할 수 없다.
- 현재 모의 구성은 EBS 암호화 및 계정·keyFile 인증을 사용한다. 전송 구간 TLS와 실제 로그 수집기, TTL 삭제 정책, 정기 백업 자동화는 포함하지 않는다. 민감한 운영 로그를 넣기 전에 TLS와 별도 백업, 보존 정책을 준비한다.

## 검증

저장소 루트에서 실행한다. Terraform은 AWS mock과 plan을 사용한다. 삭제 보호가 설정된 EBS에 mock apply 후 파괴를 시도하지 않는다.

```bash
terraform -chdir=env init -backend=false -input=false -lockfile=readonly
terraform -chdir=env validate
terraform -chdir=env test -no-color
python3 -B -m unittest discover -s scripts
docker run --rm --network none \
  --mount "type=bind,src=$PWD/modules/mongodb_ha,dst=/test,readonly" \
  --entrypoint bash mongo@sha256:2e7d41a1f44c2298ee549ab9be485f1e09fc80864b39d55b2a738d7bd8651208 /test/smoke.sh
```

Docker 시험은 컨테이너 내부에서만 임시 데이터 디렉터리 세 개와 세 포트를 사용한다. 실제 mongod와 동일한 초기화 코드를 실행한다. Primary 강제 종료 후 기존 드라이버로 쓰기가 재개되는 시간, 과반 승인 문서 보존, 기존 디스크를 사용한 재합류와 복제, 과반수 상실 후 쓰기 차단 및 복구를 확인한다. EC2 API, ENI 연결, 실제 EBS 마운트, WAS 연동 시간은 측정하지 않는다.

AWS에서 후속으로 확인할 항목은 다음과 같다.

- [ ] 세 호스트의 AZ와 서브넷이 동일하고, 각 ENI와 EBS ID가 Terraform 출력 순서와 일치한다. 마운트와 Exporter 수집이 정상이다.
- [ ] `rs.status()`에서 PRIMARY 1개와 SECONDARY 2개를 확인한다. 과반 쓰기로 식별 가능한 테스트 문서를 저장하고 권한 있는 검증 계정으로 조회한다.
- [ ] Primary EC2를 한 대만 종료한다. 기존 드라이버의 첫 쓰기 재개와 세 멤버의 복제 정상화 시각을 구분해 기록한다. 교체된 호스트가 같은 DNS·ENI·EBS를 재사용하며 이전 문서가 유지되는지 확인한다.
- [ ] 복제 정상화 후 Secondary 한 대를 교체한다. 불필요한 선출과 주소 변경이 없는지 확인한다.

## 장애 대응과 롤백

- `mongodb-ha-prepare`, `mongodb-ha`, `mongodb-ha-init`, `mongodb-ha-exporter` 서비스 순서로 확인한다. 과반을 잃으면 복구 가능한 원래 멤버를 우선 기동한다. 기존 멤버가 살아 있는 상태에서 강제 분리, 빈 디스크 초기화, 강제 재선출을 시도하지 않는다.
- 변경 전에는 별도 백업을 만들고 복원 시험을 한다. 예를 들어 MongoDB Database Tools의 `mongodump --oplog` 전체 백업을 별도 암호화 저장소에 보관하고 격리된 세트에서 `mongorestore --oplogReplay`로 복구한 뒤 문서와 권한을 대조한다. 복제와 볼륨 보존만으로 잘못된 삭제를 복구할 수는 없다.
- 롤백은 애플리케이션 로그 유입을 중지하고 이전 시작 템플릿으로 돌아간 뒤 Secondary부터 한 번에 한 대씩 교체한다. 매번 복제 정상화를 확인한다. EBS에는 `prevent_destroy`가 있다. 스택 제거 전에 볼륨 보존과 백업을 먼저 확인한다. 설정 파일에서 모듈 자체를 제거하면 삭제 보호가 유지되지 않을 수 있다.
