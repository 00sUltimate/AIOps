# k6 Bastion

기본값은 `loadtest_enabled = false`다. 사용할 때만 기존 배포 입력 `TFVARS_JSON`에 `"loadtest_enabled": true`를 추가한다. [기존 배포 절차](../../docs/deployment.md)에 따라 main에서 Reviewed infrastructure를 실행한다. 전체 plan에 다른 리소스 변경이 없는지 확인한 뒤 적용을 승인한다.

기본 AZ의 퍼블릭 서브넷에 Amazon Linux 2023 기반 t3.small 한 대와 자동 할당 공인 IPv4, 암호화된 gp3 8 GiB, 전용 IAM 역할과 보안 그룹이 생긴다. SSH 키와 인바운드 규칙은 없다. 발신은 TCP 80과 443만 허용한다. 배포 계정은 `aiops-host-loadtest` 역할 관리와 PassRole, EC2 콘솔 출력 조회 권한이 필요하다.

첫 부팅에 [k6 v2.4.0](https://github.com/grafana/k6/releases/tag/v2.4.0) 압축 파일의 SHA-256을 확인하고 설치한다. SSM Agent 실행 상태, k6 버전 및 스크립트 구문 확인에 성공하면 콘솔에 `AIOPS-STORAGE loadtest READY`를 남긴다. 기존 준비 확인 스크립트가 이 표식을 기다린다. 실패할 경우 EC2 시스템 로그와 `/var/log/aiops-storage.log`를 확인한다.

## 접속과 확인

Terraform 출력 `loadtest.session_url` 또는 EC2 콘솔에서 해당 인스턴스의 Session Manager로 접속한다. 사용자에게 세션 시작 권한이 있어야 한다. 접속과 서비스 요청은 따로 확인한다.

```bash
/usr/local/bin/k6 version
/usr/local/bin/k6 inspect --env BASE_URL=http://127.0.0.1 /opt/aiops-loadtest/health.js
```

부팅 중에는 요청을 보내지 않는다. 승인된 테스트 대상의 주소를 지정하고 아래 명령을 직접 실행하면 `GET /healthz`를 한 번 호출한다.

```bash
/usr/local/bin/k6 run --no-usage-report --env BASE_URL=https://test.example.invalid /opt/aiops-loadtest/health.js
```

## 정리

EC2, 공인 IPv4, EBS 및 전송 비용이 발생할 수 있다. 실험 결과를 보관한 뒤 `loadtest_enabled`만 false로 되돌리고 plan에서 `module.loadtest`에 속한 자원만 제거되는지 확인한다. 전체 환경을 삭제하는 destroy 옵션은 사용하지 않는다. 부팅 스크립트 변경에 따른 인스턴스 교체나 서버 제거 시 루트 볼륨도 삭제된다.
