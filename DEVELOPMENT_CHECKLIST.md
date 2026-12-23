# AIOps 개발 체크리스트

2인 팀 기준으로 각 단계의 코드 검증과 AWS 확인을 구분한다. 한 사람이 변경을 맡고 다른 사람이 PR에서 코드와 변경 범위를 확인한다. AWS 배포가 필요한 항목은 실제로 확인한 뒤 체크한다.

## 1. Bootstrap

- [x] S3 상태 버킷과 DynamoDB 잠금 테이블을 정의한다.
- [x] S3 버전 관리, 저장 시 암호화, 공개 차단, HTTPS 강제, Terraform의 버킷 삭제 방지를 설정한다.
- [x] 입력값 예시, 다음 단계에서 사용할 출력값, Git 제외 규칙을 준비한다.
- [x] 오너가 최초 배포하고 팀원이 공유 backend를 쓰는 절차를 기록한다.
- [x] 로컬에서 Terraform 포맷과 구성 유효성을 검증한다.
- [x] bootstrap 상태를 자기 버킷의 별도 경로에 두고, main 수동 실행 워크플로에서 계획·적용·상태 이전과 실패 시 보존을 하도록 구성한다.
- [ ] Bootstrap state 워크플로를 `apply` 없이 실행해 계정과 버킷 이름, 계획을 리뷰한 뒤 `apply`로 실행한다.
- [ ] 배포 후 상태 버킷과 잠금 테이블, 버킷의 `bootstrap/terraform.tfstate`를 확인한다. 정적 키는 유지하고 보관·교체 절차를 따른다.

완료 기준은 `env/`가 사용할 상태 저장소와 잠금 테이블을 코드로 재현할 수 있는 것이다. 실제 AWS 리소스 생성은 별도로 기록한다.

## 2. env 기본 설정

- [x] `backend.hcl`과 `terraform.tfvars`의 입력값 및 사용법을 정리한다.
- [x] 공용 상태 경로를 코드에 두고 S3 backend와 AWS Provider에 프로젝트 계정 검사를 설정한다.
- [ ] 두 사람의 AWS CLI 프로필이 같은 프로젝트 계정에 연결되는지 확인한다.
- [ ] AWS 적용 시 두 사람의 프로필로 공유 S3 backend 초기화와 DynamoDB 잠금 동작을 확인한다.
- [x] AWS 연결 없이 포맷, 구성, 계정 ID 입력 검증을 통과한다.

## 3. Network

- [x] VPC CIDR과 2개 가용 영역의 public, app private, data private 서브넷 CIDR을 정한다.
- [x] VPC, 서브넷, Internet Gateway, 라우팅 테이블과 연결을 구현한다.
- [x] EC2 NAT 한 대와 두 app private 서브넷의 HTTP·HTTPS 아웃바운드 경로를 구성한다. data private은 VPC 내부 경로만 사용한다.
- [x] VPC ID와 AZ별 서브넷 ID를 `env/`에서 참조하고 출력할 수 있게 한다.
- [x] 첫 번째 AZ를 기본 배치 구역으로 지정하고 두 번째 AZ의 app private 서브넷을 확장용으로 노출한다.
- [x] 로컬에서 Terraform 구성, 서브넷 CIDR, 라우팅 연결, NAT 보안 규칙과 시작 스크립트 문법을 검증한다.
- [ ] AWS 배포 후 기본 app 서브넷의 HTTPS 연결과 data private의 인터넷 기본 경로가 없는지 확인한다.

## 4. Common

- [x] ALB → WAS → PgBouncer → PostgreSQL 연결과 앱의 외부 웹 통신을 Security Group에 반영한다.
- [x] 앱 EC2용 Session Manager 역할과 Instance Profile을 정의하고 사용 방법을 기록한다.
- [x] 데이터 서브넷의 인터넷 경로를 보류하고, 데이터 계층에서 시작하는 연결을 PgBouncer → PostgreSQL로 제한한다.
- [x] 로컬에서 보안 그룹과 IAM 구성 및 허용 규칙을 검증한다.
- [ ] AWS 배포 후 ALB → WAS 연결과 앱 EC2의 Session Manager 접속을 확인한다.

## 5. Compute / Storage

- [x] ECR, private ECS on EC2, public ALB 및 임시 WAS를 연결하는 코드를 작성한다.
- [x] ECS 호스트를 `primary`(온디맨드 1대)와 `scale-out`(스팟 0~3대) 그룹으로 나누고 WAS 태스크 1개로 시작하도록 구성한다.
- [x] WAS 서비스의 오토 스케일링(1~4개, 평균 CPU 60%)과 코어의 최대치 조정 권한을 코드로 작성하고 모의 테스트로 검증한다.
- [ ] AWS에서 부하를 걸어 태스크 증감과 코어의 최대치 조정을 확인한다.
- [x] ECR 준비 단계와 임시 WAS 배치 단계를 로컬에서 검증한다.
- [ ] AWS 배포 후 임시 WAS의 ALB 응답, 헬스 체크와 앱 EC2의 Session Manager 접속을 확인한다.
- [ ] AI 서버의 실행 환경과 필요한 저장 방식을 결정한다.
- [x] 기본 AZ의 Data private 서브넷에 PostgreSQL과 PgBouncer용 EC2를 정의하고 사설 접속 정보를 출력한다.
- [x] PostgreSQL에 별도 암호화 EBS 볼륨을 연결하는 코드를 작성한다.
- [x] Storage 활성화 전후의 배치와 EBS 암호화 설정을 로컬에서 검증한다.
- [x] PostgreSQL 복제본 대기 노드, Nginx 읽기 포트, 코어의 노드 수 조정 권한을 코드로 작성하고 모의 테스트로 검증한다.
- [ ] AWS에서 복제본을 0 → 1로 늘려 복제와 읽기 전환을 확인한다.
- [x] Redis 복제본 대기 노드, 복제 규칙, 코어의 노드 수 조정 권한을 코드로 작성하고 모의 테스트로 검증한다.
- [ ] AWS에서 Redis 복제본을 0 → 1로 늘려 복제를 확인한다.
- [x] MongoDB 비투표 멤버 대기 노드, 복제 규칙, 코어의 노드 수 조정 권한을 코드로 작성하고 모의 테스트로 검증한다.
- [ ] AWS에서 MongoDB 멤버를 0 → 1 → 0으로 바꿔 합류와 이탈을 확인한다.
- [ ] PostgreSQL·PgBouncer AMI와 관리 경로를 준비하고, 볼륨 마운트·인증·PgBouncer 경유 쓰기와 읽기를 확인한다.
- [ ] Redis와 MongoDB의 접속 경로를 각각 구성한다.
- [ ] WAS에서 각 데이터 저장소 연결을 확인하고 데이터 보존·복구 절차를 검증한다.

## 6. Observability

- [x] 기본 AZ의 사설 EC2에서 DockerSource의 Prometheus, Alertmanager, Grafana 이미지를 다이제스트로 실행하는 코드를 작성한다.
- [x] 로컬에서 모니터링 배치와 시작 스크립트를 검증한다.
- [ ] AWS 배포 후 Session Manager로 접속해 세 컨테이너의 상태를 검증한다.
- [ ] 인프라와 DB의 지표 수집을 구성한다.
- [ ] 기준 부하와 장애 상황을 만들어 수집 지표와 경보를 확인한다.
- [x] 코어 호스트, Alertmanager 웹훅 연결, WAS 서비스로 한정한 조치 권한을 코드로 작성하고 모의 테스트로 검증한다.
- [ ] AWS 배포 후 [코어 확인 절차](docs/core.md#확인)로 웹훅 수신과 판단 기록을 확인한다.
- [ ] 수집한 지표를 AI 분석에 전달하고 이상 탐지 결과를 확인한다.
- [ ] AI가 확장 AZ의 앱 인스턴스를 늘리도록 연결하고, 처음 띄운 인스턴스의 HTTPS 연결과 서비스 등록을 확인한다.

## 7. CI/CD 완성

- [x] PR에서 Terraform fmt, bootstrap·env validate, 다섯 모듈의 모의 테스트를 실행하도록 구성한다.
- [ ] 백엔드 레포에서 PR 시 애플리케이션 테스트가 실행되는지 확인한다.
- [x] 기존 ECR을 조회하고 WAS가 설정한 상태 검사 경로를 사용하도록 구성한다.
- [x] bootstrap에 plan과 apply용 선택적 OIDC 역할 정의를 둔다. 현재 `deploy.yml`은 정적 키로 인증하며 이 역할을 쓰지 않는다.
- [ ] GitHub 환경 보호 및 실제 AWS 인증을 확인한다.
- [x] 버전별 WAS 이미지 검증과 승인형 ECS 배포 경로를 구현한다.
- [ ] 실제 WAS의 DB, JWT 시크릿, 메모리를 준비한 뒤 첫 릴리스를 검증한다.
- [x] main 수동 실행, 환경별 팀원 승인, 계획·커밋 재검증을 구성한다.
- [ ] 실제 원격 상태에서 계획과 승인 후 적용을 검증한다.
- [x] 배포 후 목표 리비전과 HTTP 200 검사, 롤백 감지 및 재시도 제한을 모의 테스트로 검증한다.
- [ ] 실제 AWS에서 정상 배포, 실패 후 복구 및 Grafana 상태를 검증한다.
