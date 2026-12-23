# AIOps 현재 파일 구조

현재 공유 코드와 설정 파일 기준의 구조입니다. `.git/`, `.terraform/`, 로컬 상태 파일 및 개인 배포 설정은 생략했습니다.

```text
AIOps/
├── .github/
│   ├── workflows/
│   │   ├── bootstrap.yml          # bootstrap 수동 계획·적용과 상태 이전
│   │   ├── deploy.yml             # 변경 계획·승인 및 WAS 릴리스
│   │   └── terraform.yml          # Terraform 포맷·구문 검증 및 모듈 테스트 CI
│   └── pull_request_template.md   # PR 작성 양식
├── bootstrap/                    # Terraform 상태 저장소 생성
│   ├── .terraform.lock.hcl        # AWS Provider 선택 버전·체크섬 기록
│   ├── backend.tf                 # 자기 상태용 S3 backend 선언
│   ├── github-oidc.tf             # GitHub 환경별 선택적 IAM 역할
│   ├── tests/github-oidc.tftest.hcl
│   ├── main.tf                    # 상태용 S3 버킷·DynamoDB 잠금 테이블
│   ├── outputs.tf                 # 생성한 버킷·테이블 이름 출력
│   ├── providers.tf               # AWS 리전·기본 태그 설정
│   ├── terraform.tfvars.example   # 상태 버킷·잠금 테이블 입력 예시
│   ├── variables.tf               # 버킷 이름·리전·잠금 테이블·태그 입력
│   └── versions.tf                # Terraform·Provider 버전 제약
├── docs/
│   ├── bootstrap.md               # bootstrap 워크플로 설정·실행·복구 절차
│   ├── core.md                    # 코어 켜기·확인·비밀값 교체 절차
│   ├── deployment.md              # AWS 인증, 배포 승인, 복구 운영 절차
│   └── was-monitoring.md          # 모니터링 호스트 켜기, SSM 접속, 운영 화면 공개
├── env/                          # 실제 인프라 배포의 루트 모듈
│   ├── .terraform.lock.hcl        # AWS Provider 선택 버전·체크섬 기록
│   ├── was-release.auto.tfvars.json # 검토한 WAS 태그와 다이제스트
│   ├── backend.hcl.example        # S3 상태 저장 위치·잠금 설정 예시
│   ├── backend.tf                 # Terraform S3 backend 선언
│   ├── core.tf                    # 코어 호스트·조치 권한·Alertmanager 웹훅 연결
│   ├── main.tf                    # 하위 모듈 호출·연결
│   ├── mongodb_replica.tf         # MongoDB 비투표 멤버 대기 노드
│   ├── postgres_replica.tf        # PostgreSQL 복제본 대기 노드
│   ├── redis_replica.tf           # Redis 복제본 대기 노드
│   ├── outputs.tf                 # 네트워크·공통 보안·Compute·Storage·Observability·코어 출력
│   ├── providers.tf               # AWS 리전·기본 태그 설정
│   ├── terraform.tfvars.example   # 실제 배포 입력값 예시
│   ├── tests/
│   │   ├── common.tftest.hcl       # 보안 그룹·IAM 구성 테스트
│   │   ├── compute.tftest.hcl      # ECR·ECS·ALB 구성 테스트
│   │   ├── container_host.tftest.hcl # 컨테이너 호스트·스팟 대기 노드 테스트
│   │   ├── core.tftest.hcl         # 코어의 배선·조치 권한·켜짐 조건 테스트
│   │   ├── mongodb_replica.tftest.hcl # MongoDB 비투표 멤버 대기 노드·코어 조정 권한 테스트
│   │   ├── network.tftest.hcl      # AWS 연결 없는 네트워크 구성 테스트
│   │   ├── observability.tftest.hcl # 모니터링 호스트의 이미지·권한·게시 주소 테스트
│   │   ├── postgres_replica.tftest.hcl # 복제본 대기 노드·읽기 경로·코어 조정 권한 테스트
│   │   ├── public_consoles.tftest.hcl # 운영 화면 공개의 규칙·연결·Grafana 게시·켜짐 조건 테스트
│   │   ├── redis_replica.tftest.hcl   # Redis 복제본 대기 노드·코어 조정 권한 테스트
│   │   ├── storage.tftest.hcl      # 사설 DB 호스트·EBS 배치 테스트
│   │   └── web.tftest.hcl          # 웹 CloudFront 켜짐 조건·/api/* 전달 테스트
│   ├── variables.tf               # AWS 계정·리전·네트워크 입력
│   └── versions.tf                # Terraform·Provider 버전 제약
├── examples/
│   └── temporary-was/             # 연결 검증용 임시 WAS와 Dockerfile
├── modules/                      # 기능별 하위 모듈
│   ├── common/                    # 계층별 Security Group·앱 관리 권한
│   │   ├── iam.tf                 # 앱 EC2의 Session Manager 역할·프로필
│   │   ├── main.tf                # 보안 그룹과 허용 규칙
│   │   ├── outputs.tf
│   │   ├── variables.tf
│   │   └── versions.tf
│   ├── compute/                   # ECR·ECS on EC2·ALB
│   │   ├── alb.tf
│   │   ├── consoles.tf        # 운영 화면의 ALB 대상 그룹·호스트 규칙·DNS (선택)
│   │   ├── ecs.tf
│   │   ├── main.tf
│   │   ├── outputs.tf
│   │   ├── variables.tf
│   │   ├── versions.tf
│   │   └── workers.tf
│   ├── container_host/            # ECR 이미지 하나를 실행하는 사설 EC2 한 대 또는 스팟 대기 노드(ASG 0~1대)
│   │   ├── bootstrap.sh.tftpl
│   │   ├── env_file.py            # 시크릿과 평문 값으로 컨테이너 env 파일 생성
│   │   ├── main.tf
│   │   ├── outputs.tf
│   │   ├── test_env_file.py
│   │   ├── variables.tf
│   │   └── versions.tf
│   ├── network/                   # VPC·서브넷·NAT·라우팅
│   │   ├── main.tf
│   │   ├── nat-user-data.sh
│   │   ├── nat.tf
│   │   ├── outputs.tf
│   │   ├── subnets.tf
│   │   ├── variables.tf
│   │   └── versions.tf
│   ├── observability/             # Prometheus·Alertmanager·Grafana 호스트
│   │   ├── bootstrap.sh.tftpl
│   │   ├── iam.tf
│   │   ├── main.tf
│   │   ├── outputs.tf
│   │   ├── variables.tf
│   │   └── versions.tf
│   ├── storage/                   # PostgreSQL·PgBouncer 배치 기반
│   │   ├── ebs.tf                 # 암호화 데이터 볼륨과 연결
│   │   ├── main.tf
│   │   ├── outputs.tf
│   │   ├── variables.tf
│   │   └── versions.tf
│   └── web/                       # 기존 S3 웹 번들용 CloudFront·www 별칭 (선택)
│       ├── main.tf                # 배포·OAC·버킷 정책·SPA 함수·Route 53 별칭
│       ├── outputs.tf
│       ├── spa.js                 # 확장자 없는 경로를 /index.html로 바꾸는 함수
│       ├── variables.tf
│       └── versions.tf            # us-east-1 provider 별칭 요구
├── scripts/
│   ├── bootstrap.py              # bootstrap 상태 판별·적용·상태 이전과 보존
│   ├── deploy.py                 # 계획 비교와 승인 후 적용
│   ├── verify.py                 # ECS 리비전·ALB 상태 확인
│   ├── test_bootstrap.py
│   ├── test_deploy.py
│   └── test_verify.py
├── .gitignore                    # 상태 파일·실제 tfvars 등 Git 제외
├── .pre-commit-config.yaml       # 커밋 전 fmt·validate·TFLint 설정
├── .terraform-version            # Terraform 사용 버전: 1.9.8
├── .tflint.hcl                   # AWS Terraform 린트 설정
├── DEVELOPMENT_CHECKLIST.md      # 단계별 구현 및 배포 확인 항목
├── README.md                     # 저장소 개요·사용법
└── STRUCTURE.md                  # 현재 파일 구조 설명
```

`bootstrap/`은 상태 저장소를, `modules/network/`는 VPC와 서브넷 및 외부 연결을 정의합니다. `env/main.tf`는 VPC ID를 `common`에 넘겨 공통 보안 그룹을 구성합니다. `compute`는 서브넷, 보안 그룹과 IAM 프로필을 받아 ECS 서비스와 ALB를 구성합니다.
