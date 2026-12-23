# k6 Bastion

기본값은 `loadtest_enabled = false`다. 사용할 때만 기존 배포 입력 `TFVARS_JSON`에 `"loadtest_enabled": true`를 추가한다. [기존 배포 절차](../../docs/deployment.md)에 따라 main에서 Reviewed infrastructure를 실행한다. 전체 plan에 다른 리소스 변경이 없는지 확인한 뒤 적용을 승인한다.

기본 AZ의 퍼블릭 서브넷에 Amazon Linux 2023 기반 t3.small 한 대와 자동 할당 공인 IPv4, 암호화된 gp3 8 GiB, 전용 IAM 역할과 보안 그룹이 생긴다. 기본 설정은 SSH 키와 인바운드 규칙 없이 [Session Manager](https://docs.aws.amazon.com/systems-manager/latest/userguide/getting-started-create-iam-instance-profile.html)를 사용한다. 발신은 TCP 80과 443만 허용한다. 배포 계정은 `aiops-host-loadtest` 역할 관리와 PassRole, EC2 콘솔 출력 조회 권한이 필요하다.

첫 부팅에 [k6 v2.4.0](https://github.com/grafana/k6/releases/tag/v2.4.0) 압축 파일의 SHA-256을 확인하고 설치한다. SSM Agent 실행 상태, k6 버전 및 스크립트 구문 확인에 성공하면 콘솔에 `AIOPS-STORAGE loadtest READY`를 남긴다. 기존 준비 확인 스크립트가 이 표식을 기다린다. 실패할 경우 EC2 시스템 로그와 `/var/log/aiops-storage.log`를 확인한다.

## 접속과 확인

배포 후 EC2 콘솔에서 `aiops-loadtest-bastion`의 Session Manager로 접속한다. Terraform 상태 조회 권한이 있으면 루트에서 다음 명령으로 인스턴스 ID, 현재 공인 IPv4, 리전과 콘솔 접속 링크를 확인할 수 있다. 비활성화하면 `loadtest` 출력이 사라진다.

```powershell
$bastion = terraform -chdir=env output -json loadtest | ConvertFrom-Json
if (!$bastion.instance_id) { throw 'Bastion 접속 정보를 확인할 수 없습니다.' }
$bastion
```

### Session Manager

콘솔에서는 `session_url`을 연다. CLI를 사용하려면 PC에 AWS CLI와 Session Manager 플러그인을 설치하고 세션 시작 권한이 있는 프로젝트 프로필을 사용한다. EC2의 준비 표식은 로컬 에이전트와 k6 설치 확인용이다. 연결이 되지 않으면 먼저 Systems Manager에서 대상이 Online인지, 현재 AWS 계정과 리전이 맞는지 확인한다.

```powershell
aws ssm start-session --region $bastion.region --target $bastion.instance_id
```

### 공인 IPv4로 직접 SSH 접속하기 (선택)

직접 SSH가 필요할 때만 기존 배포 입력에 아래 두 항목을 설정한다. 예시 값은 해당 리전에 등록된 EC2 키 페어 이름과 접속 PC가 인터넷에 나갈 때 사용하는 공인 IPv4로 교체한다. 개인 키는 PC에 보관하고 Terraform 입력이나 Git에 넣지 않는다.

```json
{
  "loadtest_enabled": true,
  "loadtest_ssh": {
    "key_name": "example-bastion-key",
    "source_cidr": "203.0.113.10/32"
  }
}
```

지정한 단일 IPv4에서 들어오는 TCP 22만 허용한다. `loadtest_ssh`를 생략하거나 null로 두면 SSH 인바운드 규칙이 없고 `ssh_target`도 null이다. 키 페어를 추가, 변경 또는 제거하면 EC2가 교체될 수 있다. 저장할 실험 결과는 먼저 복사한다. 인스턴스를 재시작하거나 교체했다면 EC2 콘솔에서 현재 공인 IP를 다시 확인한다.

아래 명령을 실행할 때 키 파일 경로를 실제 경로로 바꾼다. 처음 접속할 때는 [AWS SSH 접속 안내](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/connect-linux-inst-ssh.html)에 따라 호스트 지문을 확인한다.

```powershell
if (!$bastion.ssh_target) { throw 'SSH 옵션이 꺼져 있습니다.' }
ssh -i "$HOME\.ssh\example-bastion-key.pem" $bastion.ssh_target
```

### 서버에서 설치 확인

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
