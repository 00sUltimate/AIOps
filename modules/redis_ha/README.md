# Redis 캐시 장애 훈련 환경 (#26)

`env/redis_ha.tf`의 기본값은 `redis_ha = null`이다. 활성화하면 기본 AZ의 데이터 서브넷 하나에 전용 ASG가 생긴다. 기존 VPC의 다른 AZ, PostgreSQL, ECS, MongoDB 설정은 유지한다.

```text
WAS ── Sentinel 3곳에 현재 Primary 조회 (26379)
  └── 현재 Primary에 직접 GET / SET (6379)

같은 데이터 서브넷 · ASG 최소/희망/최대 3대
  node-1    Redis + Sentinel + Redis Exporter + Node Exporter
  node-2    Redis + Sentinel + Redis Exporter + Node Exporter
  node-3    Redis + Sentinel + Redis Exporter + Node Exporter
```

## 장애 모델

- EC2 한 대 또는 프로세스 하나의 중단을 연습한다. ASG는 EC2 상태를 기준으로 호스트를 교체한다. systemd가 개별 프로세스를 복구한다. Sentinel 3개 중 2개가 장애를 판단하고 과반 승인을 얻은 Sentinel이 Replica를 승격한다. 전체 AZ 장애 시에는 자동 승격할 수 없다.
- EC2마다 기본 NIC 외에 고정 사설 ENI 하나를 장치 번호 1에 연결한다. 동일한 ENI를 두 인스턴스가 동시에 사용할 수 없다. 경합하면 준비 서비스를 재시도한다. 종료 후 새 호스트가 빈 ENI를 가져가므로 Route 53 사설 A 레코드 3개와 Sentinel이 광고하는 주소는 유지된다. 교체 시 기존 호스트를 종료한 뒤 다음 호스트를 시작해야 한다.
- DynamoDB 조건부 쓰기로 첫 ENI에서만 최초 빈 Primary 기동을 한 번 허용한다. 각 Sentinel도 주소별로 최초 기동을 기록한다. 이후 Redis는 Sentinel 두 곳이 같은 주소를 알리고 대상이 실제 Primary임을 확인한 뒤에만 Replica로 기동한다. 기존 Primary 주소가 자신이면 승격을 기다린다. Sentinel은 재시작 때 쓰기 가능한 설정을 재사용하고, 디스크까지 교체되면 다른 두 Sentinel에서 주소를 다시 얻는다.
- 동기화된 Replica가 하나 이상 있어야 쓰기를 허용한다. 허용 지연은 10초다. 네트워크 단절 중 중복 쓰기를 완전히 막지는 못한다. 256 MiB, `allkeys-lfu`, 비동기 복제, RDB 주기 저장과 AOF 비활성화 구성이므로 유실 가능한 캐시에만 사용한다. 원본은 PostgreSQL에 유지한다.
- 모의 환경의 AZ 간 복제 트래픽을 피한다. 활성화 기간에는 t3.micro 3대와 루트 EBS, EC2·Secrets Manager용 인터페이스 엔드포인트 2개, Route 53 사설 영역, DynamoDB 요청 등 비용이 발생한다. 추후 AZ 단위 장애 훈련이 필요하면 세 AZ로 분산하는 방안을 따로 검토한다.

## 배포 전 준비

1. 소유 계정의 x86_64 EBS 기반 Amazon Linux 2023 AMI를 준비한다. [amazon-ec2-net-utils](https://docs.aws.amazon.com/linux/al2023/ug/networking-service.html)와 systemd-networkd의 ENI 자동 구성, cloud-init, `/usr/bin/python3`의 boto3, `redis` 사용자와 그룹, PATH에 등록된 Redis 7.4의 `redis-server` 및 `redis-cli`가 필요하다. 독립 Redis·Sentinel 서비스의 자동 시작은 끈다. 부팅 시 외부 인터넷에서 내려받는 파일은 없다.
2. `/usr/local/bin/redis_exporter`와 `node_exporter.service`를 AMI에 설치한다. Node Exporter에 `--collector.textfile.directory=/var/lib/redis-ha-metrics`를 설정한다. [DockerSource](https://github.com/00sUltimate/DockerSource/blob/main/README.md)의 Redis 7.4 및 Redis Exporter v1.99.0을 기준으로 한다. 단일 컨테이너의 기존 시작 스크립트와 Nginx 경로는 사용하지 않는다. 이 모듈은 호스트에서 프로세스를 직접 관리한다.
3. 같은 리전의 Secrets Manager에 AWS 관리 키로 암호화한 JSON 시크릿 하나를 준비한다. `cache`, `replication`, `monitor`, `sentinel`, `discovery`, `metrics`에 서로 다른 임의 문자열을 넣는다. 각 값은 영문, 숫자, 밑줄, 하이픈으로 구성된 24~128자다. WAS에는 cache와 discovery 값만 별도 주입한다. 호스트는 인스턴스 역할로 런타임에 읽는다. 전체 시크릿, 설정 파일, 환경 변수, 인증 로그를 공유하지 않는다. 기존 Sentinel 설정에 인증값이 저장되므로 이 버전은 무중단 시크릿 교체를 지원하지 않는다.
4. 데이터 라우팅 테이블에 기존 DynamoDB 게이트웨이 엔드포인트가 없는지 확인한다. 이 모듈은 해당 테이블에 부트스트랩 테이블 쓰기용 경로를 연결한다. 기본 서브넷에 EC2 기본 NIC와 고정 ENI, 인터페이스 엔드포인트를 위한 여유 주소가 필요하다. `<name>-redis.internal` 영역과 ASG 및 테이블 이름도 중복되지 않아야 한다.
5. 로컬 tfvars에 아래 값의 실제 ID와 ARN을 넣는다. `terraform -chdir=env plan`에서 기존 인스턴스 교체·삭제가 없는지 확인한 뒤 격리된 모의 환경에 배포한다. 시작 템플릿 변경은 기존 노드를 자동 교체하지 않는다. 새 AMI 적용 시 Replica부터 한 대씩 교체하고 매번 아래 준비 조건을 확인한다.

```hcl
redis_ha = {
  ami_id     = "ami-0123456789abcdef0"
  secret_arn = "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:redis-abcdef"
}
```

## WAS와 관측 연동

`terraform -chdir=env output -json redis_ha`에서 접속 목록과 그룹 이름을 얻는다. [TripAdvisor](https://github.com/00sUltimate/TripAdvisor/blob/main/src/main/resources/application.yml) 배포 시 아래 Spring 환경 변수를 적용한다. 클라이언트는 Lettuce의 Sentinel 모드를 사용하고 읽기와 쓰기를 현재 Primary에 보낸다. WAS 태스크 정의와 외부 저장소는 이 모듈이 수정하지 않는다.

| 환경 변수 | 값 |
| --- | --- |
| SPRING_DATA_REDIS_SENTINEL_MASTER | 출력의 `group` |
| SPRING_DATA_REDIS_SENTINEL_NODES | 출력의 `sentinel_nodes`를 쉼표로 연결 |
| SPRING_DATA_REDIS_SENTINEL_USERNAME | `discovery` |
| SPRING_DATA_REDIS_SENTINEL_PASSWORD | discovery 시크릿 값 |
| REDIS_PASSWORD | cache 시크릿 값. Redis 사용자 이름은 `default` |

기존 연결·명령 제한 시간 100ms와 장소 캐시 TTL 5분을 시작점으로 삼는다. 장애 중에는 무제한 재시도를 피하고 캐시 오류 시 원본 조회 경로를 사용한다. WAS와 PostgreSQL이 모두 정상일 때만 원본 조회가 가능하다.

모니터링 활성화 시 모니터링 SG에만 9121·9100을 연다. 기존 Prometheus의 `scrape_configs`에 `redis_exporters`와 `node_exporters` 출력 목록을 각각 별도 job의 `static_configs.targets`로 등록한다. 이 모듈은 기존 모니터링 EC2를 교체하거나 Prometheus 설정을 덮어쓰지 않는다.

| 권장 점검 | 경보 시작값 |
| --- | --- |
| CloudWatch ASG GroupInServiceInstances | 3 미만이 2분 이상 |
| Redis Exporter의 redis_up, 역할, 연결된 Replica 수, 복제 오프셋, 메모리 사용률 | Primary 수가 1이 아니거나 연결된 Replica가 2 미만으로 1분 지속, 복제 오프셋 차이가 1분간 계속 증가, 메모리 90% 이상 5분 |
| Node Exporter의 aiops_redis_sentinel_quorum 및 aiops_redis_sentinel_replicas_ready | 하나라도 0이거나 수집 누락이 1분 지속. textfile 갱신 시각도 확인 |
| WAS 로그의 캐시 오류와 원본 대체 조회량, DB 부하 | 장애 시험 직전 5분 평균의 2배를 1분 이상 초과하면 확인 |

## 재현과 완료 판정

저장소 루트에서 아래 명령을 실행한다. Terraform 테스트는 AWS mock을 사용한다. Docker 시험은 별도 네트워크 없이 서로 다른 루프백 주소에서 실제 Redis 7.4.7과 Sentinel을 각각 세 개 실행한다. AWS와 최초 기동 기록만 모의 처리한다.

```bash
terraform -chdir=env init -backend=false -input=false -lockfile=readonly
terraform -chdir=env validate
terraform -chdir=env test -no-color
python3 -B -m unittest discover -s scripts
docker run --rm --network none \
  --mount "type=bind,src=$PWD/modules/redis_ha,dst=/test,readonly" \
  --entrypoint python3 \
  redis/redis-stack@sha256:5d5154123426693540ea6c1d9e638eae2bf2024879c839db6fcfdd7717e817c7 \
  -B /test/smoke.py
```

실제 AWS 검증은 격리된 모의 환경에서 아래 순서로 수행한다. 계정, 인증값, 원문 설정 파일을 제외하고 시간과 결과를 기록한다.

1. ASG의 EC2 3대가 동일 AZ와 서브넷에 있고 각 장치 1이 서로 다른 고정 ENI인지 확인한다. WAS 네트워크에서 모든 시드에 `SENTINEL CKQUORUM <group>`, `SENTINEL get-master-addr-by-name <group>`, `SENTINEL replicas <group>`, `SENTINEL sentinels <group>`을 실행한다. 동일 Primary, 다른 Sentinel 2개, 링크 정상인 Replica 2개를 모두 인지해야 한다. Redis의 `INFO replication`에서 동기화 완료까지 확인한다.
2. 미인증 접근, Replica 쓰기 및 WAS 계정의 관리 명령이 거부되는지 확인한다. Primary에서 테스트 키로 `SET place:test ok EX 60`, `GET place:test`, `TTL place:test`를 실행한다.
3. Primary 프로세스 중단과 Primary EC2 종료를 별도로 시험한다. 매번 WAS 설정 변경 없이 첫 캐시 쓰기와 읽기가 성공한 시각, 3대의 복제가 다시 정상화된 시각을 따로 남긴다. 이전 Primary에는 직접 쓰기가 거부돼야 한다.
4. Replica EC2를 한 대씩 연속 교체한다. Primary가 유지되고 고정 IP가 재연결되는지, 다른 Sentinel 목록에 이전 ID가 누적되지 않는지 확인한다. Sentinel 한 개 중단 시 과반 유지, 두 개 중단 시 자동 승격 중단을 확인한다.
5. WAS에서 Redis 접근을 차단해 장소 API와 상태 점검 응답, 지연, DB 쿼리 증가를 기록한다. 접근 복구 후 동일 요청에 대한 캐시 재적재와 적중을 확인한다.

## 복구와 롤백

- 장애 시 WAS의 캐시 접근을 우회하고 원본 DB의 여유 용량을 확인한다. 정족수, 사설 주소 연결, `redis-ha-prepare`, `redis-ha@sentinel`, `redis-ha@data` 서비스 순서로 조사한다. 이전 Primary를 격리하고 정상 과반이 선택한 Primary에 복제본으로만 복귀시킨다. 실행 중인 클러스터의 DynamoDB 기록은 지우지 않는다.
- 전체 캐시 유실 또는 초기 Primary 기동 기록 직후 장애로 복구할 노드가 없으면 자동 초기화를 차단한다. WAS를 우회한 상태로 기존 호스트가 모두 격리됐는지 확인한다. 모의 환경에서 `redis_ha = null` 계획을 검토해 전용 스택만 제거하고, 기존 호스트가 모두 종료된 뒤 다시 활성화해 새 캐시를 구성한다. 정상 복제 확인 후 원본에서 점진적으로 재적재한다.
- 롤백 시에는 먼저 WAS의 이전 연결 설정과 모니터링 대상을 복원한다. 이후 `redis_ha = null` 계획으로 전용 리소스를 정리한다. 캐시 데이터와 초기화 기록은 함께 폐기된다.
