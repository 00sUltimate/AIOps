# k6 Bastion

기본값은 `loadtest_enabled = false`다. 사용할 때만 기존 배포 입력 `TFVARS_JSON`에 `"loadtest_enabled": true`를 추가한다. [기존 배포 절차](../../docs/deployment.md)에 따라 main에서 Reviewed infrastructure를 실행한다. 전체 plan에 다른 리소스 변경이 없는지 확인한 뒤 적용을 승인한다.

기본 AZ의 퍼블릭 서브넷에 Amazon Linux 2023 기반 t3.small 한 대와 자동 할당 공인 IPv4, 암호화된 gp3 8 GiB, 전용 IAM 역할과 보안 그룹이 생긴다. 발신은 TCP 80과 443만 허용한다. 배포 계정은 `aiops-host-loadtest` 역할 관리와 PassRole, EC2 콘솔 출력 조회 권한이 필요하다.

첫 부팅에 [k6 v2.4.0](https://github.com/grafana/k6/releases/tag/v2.4.0) 압축 파일의 SHA-256을 확인하고 설치한다. SSM Agent 실행 상태, k6 버전 및 스크립트 구문 확인에 성공하면 콘솔에 `AIOPS-STORAGE loadtest READY`를 남긴다. 기존 준비 확인 스크립트가 이 표식을 기다린다. 실패할 경우 EC2 시스템 로그와 `/var/log/aiops-storage.log`를 확인한다.

## SSH 배포 입력

공인 IP로 직접 SSH 접속하려면 기존 `TFVARS_JSON`에 다음 두 항목을 추가한다. 프로젝트의 다른 설정은 유지한다. 예시는 실제 배포 리전에 이미 등록된 EC2 키 페어 이름과 접속자 네트워크에서 외부로 나갈 때 사용하는 공인 IPv4로 바꾼다. 개인 키는 PC에만 보관한다.

```json
{
  "loadtest_enabled": true,
  "loadtest_ssh": {
    "key_name": "example-bastion-key",
    "source_cidr": "203.0.113.10/32"
  }
}
```

지정한 IPv4 한 개에서 들어오는 TCP 22만 허용한다. 공용 NAT를 사용한다면 같은 출구 IP를 쓰는 다른 장치도 포트에 도달할 수 있다. 키 인증은 별도로 필요하다. `loadtest_ssh`를 생략하거나 null로 두면 SSH 규칙과 키 페어를 설정하지 않고 Session Manager로만 접속한다. SSH 설정을 추가하거나 제거할 때 또는 키 페어를 교체할 때는 인스턴스가 교체될 수 있으므로 기존 실험 결과를 먼저 보관한다.

## 배포 후 접속 확인

기존 백엔드가 초기화된 저장소 루트에서 상태 조회 권한이 있는 계정으로 실행한다. 아래 명령은 마지막으로 저장된 상태를 읽는다. 인스턴스 교체나 재시작 이후에는 EC2 콘솔의 최신 값과 대조한다.

```powershell
$bastion = terraform -chdir=env output -json loadtest | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or !$bastion.instance_id) { throw 'Bastion 출력이 없습니다. 배포 여부와 백엔드를 확인하세요.' }
$bastion
```

| 출력 필드 | 확인할 내용 |
| --- | --- |
| `instance_name`, `instance_id`, `region` | EC2 콘솔의 대상과 리전 일치 여부 |
| `public_ip`, `private_ip`, `subnet_id` | 공인 주소 할당 및 퍼블릭 서브넷 배치 여부 |
| `security_group_id` | SSH 사용 시 지정한 /32의 TCP 22만 수신, 발신 TCP 80 및 443 |
| `ssh_target` | SSH 사용 시 `ec2-user@공인IPv4`, 비활성화 시 null |
| `session_url` | 해당 인스턴스의 Session Manager 콘솔 링크 |

### SSH 접속

아래 키 경로는 실제 개인 키 파일 경로로 바꾼다. 처음 접속할 때는 [AWS SSH 접속 안내](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/connect-linux-inst-ssh.html)에 따라 서버의 호스트 지문을 확인한다. Terraform 상태 조회 권한이 없다면 EC2 콘솔에서 대상 인스턴스의 공인 IPv4를 확인한다.

```powershell
if (!$bastion.ssh_target) { throw 'SSH 설정이 없습니다. loadtest_ssh 입력을 확인하세요.' }
ssh -o IdentitiesOnly=yes -i "$HOME\.ssh\example-bastion-key.pem" $bastion.ssh_target
```

연결 시간이 초과되면 현재 접속자 공인 IP와 보안 그룹의 /32가 일치하는지 확인한다. 키 인증이 거부되면 해당 리전의 키 페어와 `ec2-user` 계정을 확인한다. 부팅 중 SSH를 활성화하면 `sshd`가 실행된 후에만 설치 확인을 진행한다. 서버의 `READY` 표식은 외부에서 로그인했다는 의미가 아니다.

### Session Manager 접속

서울 리전의 EC2 인스턴스 목록에서 기본 이름 `aiops-loadtest-bastion`을 찾아 인스턴스 ID를 확인한 뒤 **연결 → Session Manager → 연결**을 선택한다. Terraform 출력의 `session_url`로도 접속할 수 있다.

AWS CLI 및 Session Manager 플러그인이 설치된 PC에서 프로젝트 프로필을 사용한다. 아래 상태 조회에는 `ssm:GetConnectionStatus`, 세션 시작에는 대상 인스턴스에 대한 `ssm:StartSession` 권한이 필요하다.

```powershell
$status = aws ssm get-connection-status --region $bastion.region --target $bastion.instance_id --query Status --output text
if ($LASTEXITCODE -ne 0) { throw '상태 조회 실패. AWS 프로필과 IAM 권한을 확인하세요.' }
if ($status -ne 'connected') { throw 'SSM 연결을 확인할 수 없습니다. 아래 점검 항목을 확인하세요.' }
aws ssm start-session --region $bastion.region --target $bastion.instance_id
```

- `notconnected`라면 인스턴스 상태 검사, SSM Agent 실행 상태, `aiops-host-loadtest` 인스턴스 프로필과 리전별 SSM 엔드포인트로 나가는 HTTPS 경로를 확인한다.
- `AccessDenied`라면 현재 프로필의 계정과 리전, 대상 인스턴스 및 세션 문서 권한을 확인한다. 인스턴스 역할과 접속 사용자 권한은 별개다.
- AWS CLI 문서의 [연결 상태 확인](https://docs.aws.amazon.com/cli/latest/reference/ssm/get-connection-status.html)과 [세션 시작](https://docs.aws.amazon.com/cli/latest/reference/ssm/start-session.html)을 참고한다.

### 세션 안에서 설치 확인

아래 명령으로 에이전트가 `active`이고 k6 버전이 `v2.4.0`인지 확인한다. `inspect`는 스크립트를 읽기만 한다.

```bash
systemctl is-active amazon-ssm-agent
/usr/local/bin/k6 version
/usr/local/bin/k6 inspect --env BASE_URL=http://127.0.0.1 /opt/aiops-loadtest/health.js
```

부팅 중에는 요청을 보내지 않는다. 승인된 테스트 대상의 주소를 지정하고 아래 명령을 직접 실행하면 `GET /healthz`를 한 번 호출한다.

```bash
/usr/local/bin/k6 run --no-usage-report --env BASE_URL=https://test.example.invalid /opt/aiops-loadtest/health.js
```

## 정리

EC2, 공인 IPv4, EBS 및 전송 비용이 발생할 수 있다. 실험 결과를 보관한 뒤 `loadtest_enabled`만 false로 되돌리고 plan에서 `module.loadtest`에 속한 자원만 제거되는지 확인한다. 전체 환경을 삭제하는 destroy 옵션은 사용하지 않는다. 부팅 스크립트 변경에 따른 인스턴스 교체나 서버 제거 시 루트 볼륨도 삭제된다.
