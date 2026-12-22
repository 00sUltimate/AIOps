# 모니터링 호스트

기본 AZ의 App private 서브넷에 있는 EC2 한 대(`t3.small`)가 DockerSource의 `tripadvisor/prometheus` · `tripadvisor/alertmanager` · `tripadvisor/grafana` 이미지를 ECR에서 다이제스트로 받아 실행한다. 수집 설정 · 알림 규칙 · 대시보드는 이미지 안에 있으므로 바꾸려면 DockerSource에서 고쳐 새 다이제스트를 넣는다. EC2는 공인 IP나 인바운드 규칙이 없다. 앱 서브넷의 NAT를 거쳐 80 · 443으로만 나간다.

| 컨테이너 | EC2에서 여는 주소 | 메모리 상한 | 데이터 |
| --- | --- | --- | --- |
| Prometheus | `9090` (모든 인터페이스, 여는 보안 그룹 규칙은 아직 없음) | 640 MiB | `/srv/monitoring/prometheus`, 최대 15일 또는 8GB |
| Grafana | `127.0.0.1:3000` | 640 MiB | `/srv/monitoring/grafana` |
| Alertmanager | `127.0.0.1:9093` | 128 MiB | `/srv/monitoring/alertmanager` |

**아직 수집하는 지표가 없다.** Prometheus는 EC2의 `/etc/monitoring/targets`에서 대상 파일을 읽는데, 이 디렉터리를 채우는 작업과 수집 포트를 여는 규칙은 후속 작업이다. 그때까지 대상이 없다는 알림(`TargetsAbsent`)이 발화 상태로 남는다.

## 켜기

1. AWS 관리자가 [배포 문서](deployment.md#모니터링-선행-조건)의 이미지와 권한을 준비한다.
2. 배포 입력(`TFVARS_JSON` 또는 `env/terraform.tfvars`)에 세 다이제스트를 넣는다. 기본값 null이면 EC2 · 역할 · 네트워크 인터페이스 · 보안 그룹이 없다.

   ```hcl
   observability_images = {
     prometheus   = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
     alertmanager = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
     grafana      = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
   }
   ```

3. Alertmanager는 아래 두 입력이 모두 있을 때만 뜬다. 하나라도 null이면 컨테이너도 시크릿 읽기 권한도 만들지 않으며, Prometheus는 알림을 보낼 곳을 찾지 못한다는 오류를 로그에 남기면서 계속 동작한다. `terraform -chdir=env output observability`의 `alertmanager_enabled`로 확인한다.

   ```hcl
   alertmanager_webhook_url    = "http://10.42.0.10:8000/internal/v1/alerts"
   alertmanager_webhook_secret = { name = "aiops/example", key = "WEBHOOK_TOKEN" }
   ```

   주소는 user data에 남으므로 비밀을 넣지 않는다. 토큰은 Alertmanager가 시작할 때마다 EC2가 시크릿에서 그 키 하나만 꺼내 `/run/aiops-monitoring/alertmanager.env`(0600)로 넘긴다. Docker는 이 값을 컨테이너 설정(`/var/lib/docker/containers/<id>/config.v2.json`)에 평문으로 기록한다. 컨테이너가 도는 동안 루트 볼륨에 있고, 정상 종료하면 컨테이너와 함께 지워지지만 EC2나 Docker가 비정상 종료하면 꺼진 볼륨에 남는다. 토큰이 볼륨에 있는 동안 뜬 스냅샷에도 남는다. 루트 볼륨은 암호화되어 있고, EC2에서는 root만 이 파일이나 `docker inspect`로 토큰을 읽을 수 있다. 지금 보안 그룹은 80 · 443으로만 나가므로 다른 포트의 웹훅에는 아직 닿지 않는다.

이전 입력 `observability_enabled`는 없어졌다. 배포 입력에 남아 있으면 지운다.

## 접속과 확인

AWS CLI와 Session Manager 플러그인이 설치된 PC에서 프로젝트 AWS 프로필을 사용한다. 팀원의 IAM 권한에는 모니터링 EC2에서 세션을 시작하고 포트 전달 문서를 사용할 수 있는 권한이 있어야 한다. 프로젝트 리전이 서울인 경우 Windows PowerShell에서 아래처럼 Session Manager를 시작한다.

```powershell
$monitoring = terraform -chdir=env output -json observability | ConvertFrom-Json
aws ssm start-session --region ap-northeast-2 --target $monitoring.instance_id
```

EC2의 세션 셸에서 `sudo cat /opt/aiops-monitoring/grafana-admin-password`로 Grafana 암호를 확인한다. 이 값은 EC2에서 생성한다. 셸에서 나온 뒤 포트 전달을 시작하고, 명령을 실행한 채 브라우저에서 `http://localhost:3000`에 접속해 사용자 `admin`으로 로그인한다. Grafana의 첫 기동은 몇 분 걸릴 수 있다.

```powershell
aws ssm start-session --region ap-northeast-2 --target $monitoring.instance_id --document-name AWS-StartPortForwardingSession --parameters 'portNumber=3000,localPortNumber=3000'
```

Prometheus(`9090`)와 Alertmanager(`9093`)도 두 포트 번호만 바꿔 같은 방법으로 연다.

## 부팅 실패와 교체

- 준비 게이트가 없어 부팅이 실패해도 apply는 성공한다. 적용한 뒤 위 방법으로 Grafana와 Prometheus가 열리는지 확인한다. 안 되면 `sudo tail -n 80 /var/log/cloud-init-output.log`와 `sudo journalctl -u aiops-prometheus`(또는 `aiops-grafana`, `aiops-alertmanager`)를 본다.
- 부팅 중에 실패했다면 원인을 고친 뒤 EC2를 종료하고 다시 적용한다. 컨테이너가 죽는 것은 systemd가 10초마다 다시 시작한다.
- 다이제스트나 웹훅 입력을 바꾸면 EC2가 교체된다. 사설 IP는 별도 네트워크 인터페이스에 있어 유지되지만, 지표 기록과 Grafana의 로컬 설정 · 암호는 루트 볼륨과 함께 지워지고 새로 시작한다. 재부팅에는 남는다.
