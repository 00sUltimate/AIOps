# k6 Bastion

기본값은 `loadtest_enabled = false`다. 사용할 때만 기존 배포 입력 `TFVARS_JSON`에 `"loadtest_enabled": true`를 추가한다. [기존 배포 절차](../../docs/deployment.md)에 따라 main에서 Reviewed infrastructure를 실행한다. 전체 plan에 다른 리소스 변경이 없는지 확인한 뒤 적용을 승인한다.

기본 AZ의 퍼블릭 서브넷에 Amazon Linux 2023 기반 t3.small 한 대와 자동 할당 공인 IPv4, 암호화된 gp3 8 GiB, 전용 IAM 역할과 보안 그룹이 생긴다. SSH 키와 인바운드 규칙은 없다. 발신은 TCP 80과 443만 허용한다. 배포 계정은 `aiops-host-loadtest` 역할 관리와 PassRole, EC2 콘솔 출력 조회 권한이 필요하다.

첫 부팅에 [k6 v2.4.0](https://github.com/grafana/k6/releases/tag/v2.4.0) 압축 파일의 SHA-256을 확인하고 설치한다. SSM Agent 실행 상태, k6 버전 및 스크립트 구문 확인에 성공하면 콘솔에 `AIOPS-STORAGE loadtest READY`를 남긴다. 기존 준비 확인 스크립트가 이 표식을 기다린다. 실패할 경우 EC2 시스템 로그와 `/var/log/aiops-storage.log`를 확인한다.

## 전체 테스트 스크립트 자동 배포

기존 설정은 `health.js`만 설치한다. 전체 시나리오를 사용하려면 아래 순서대로 설정한다. 배포와 실제 부하 발생은 독립적이다. S3 게시나 부팅만으로 테스트 대상에 요청을 보내지 않는다.

1. **AIOps → Bootstrap state**. 기존 `BOOTSTRAP_TFVARS_JSON`에 `"loadtest_bucket_name": "aiops-k6-change-me"`를 추가한다. 예시 이름은 전역 고유 이름으로 바꾼다. 상태 버킷과 다른 서울 리전 비공개 버킷을 사용한다. GitHub OIDC 공급자가 이미 있다면 그대로 조회한다. 공급자가 없고 `github_actions`를 쓰지 않는 계정에서만 `"loadtest_create_provider": true`를 추가하고 이후에도 유지한다. 기존 `github_actions`를 쓰는 경우 해당 객체의 `create_provider`를 따른다.
2. bootstrap 계획에서 S3 퍼블릭 액세스 차단과 버전 관리, `aiops-loadtest-publish` 역할과 단일 객체 쓰기 정책, 필요한 경우에만 OIDC 공급자 생성을 확인하고 승인한다. bootstrap 실행 주체에 이 리소스의 관리 권한이 필요하다. 게시 역할은 [GitHub 불변 OIDC 주체](https://docs.github.com/en/actions/reference/security/oidc)를 사용해 `00sUltimate/AIOps-LoadTest`의 main만 신뢰한다.
3. **AIOps-LoadTest → Settings → Actions Variables**. `LOADTEST_BUCKET`에 버킷 이름, `LOADTEST_PUBLISH_ROLE_ARN`에 bootstrap 출력 `loadtest_publish_role_arn`(상용 AWS 기준 `arn:aws:iam::<계정 번호>:role/aiops-loadtest-publish`)을 넣는다. [게시 워크플로](https://github.com/00sUltimate/AIOps-LoadTest/pull/3)로 main의 첫 게시가 성공했는지 확인한다.
4. **AIOps → Reviewed infrastructure**. 기존 `TFVARS_JSON`에 `"loadtest_enabled": true`와 동일한 `loadtest_bucket_name`을 설정한다. env 배포 키에는 기존 호스트 역할의 인라인 정책 관리 권한이 필요하다. EC2는 자기 계정의 `k6/current.tar.gz`만 읽는다. 최초 활성화 시 user data 변경으로 기존 Bastion이 교체될 수 있으니 결과와 개인 파일을 먼저 보관한다.

초기 동기화는 최대 세 번 시도한다. 첫 설치가 실패하면 준비 확인이 실패하므로 S3 게시·권한과 서비스 로그를 확인한다. 원인을 해결한 뒤 동기화 서비스를 재시작하고 타이머를 활성화한다. 초기화가 끝나기 전 실패한 인스턴스는 준비 표식이 갱신되도록 검토된 교체 계획으로 다시 만든다.

설치 후에는 약 2분 간격으로 같은 객체를 내려받아 SHA-256, 커밋 형식, 필수 파일, 크기와 경로를 확인한다. 검증된 릴리스만 `/opt/aiops-loadtest/current`에 원자적으로 연결한다. 설치 과정에서 내려받은 스크립트를 root로 실행하지 않는다. 갱신 실패 시 이전 버전을 유지하고 다음 주기에 재시도한다.

```bash
cat /opt/aiops-loadtest/current/REVISION
systemctl status aiops-k6-sync.timer
journalctl -u aiops-k6-sync.service -n 20
```

사용자가 승인한 테스트 환경에서 직접 실행할 때는 `BASE_URL`을 지정하고 `bash /opt/aiops-loadtest/current/scripts/run.sh smoke`를 실행한다. 개인 계정은 릴리스 밖의 소유자 전용 파일에 두고 `K6_USERS_FILE`에 절대 경로를 지정한다. [시나리오별 사용법](https://github.com/00sUltimate/AIOps-LoadTest/blob/main/docs/bastion.md)을 참고한다.

롤백은 테스트 저장소 main에서 변경을 되돌려 재게시한다. 즉시 갱신하려면 `sudo systemctl start aiops-k6-sync.service`를 실행한다. 진행 중인 테스트가 참조할 수 있어 이전 릴리스는 자동 삭제하지 않는다. 장기 운영 시 디스크 사용량과 S3 버전 보관 비용을 확인한다. Bastion을 제거해도 bootstrap 버킷과 게시 역할은 남는다.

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
