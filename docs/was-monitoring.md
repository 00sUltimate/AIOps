# 모니터링 호스트

기본 AZ의 App private 서브넷에 있는 EC2 한 대(`t3.small`)가 DockerSource의 `tripadvisor/prometheus` · `tripadvisor/alertmanager` · `tripadvisor/grafana` 이미지를 ECR에서 다이제스트로 받아 실행한다. 수집 설정 · 알림 규칙 · 대시보드는 이미지 안에 있으므로 바꾸려면 DockerSource에서 고쳐 새 다이제스트를 넣는다. EC2는 공인 IP가 없고, 인바운드는 [코어](core.md)를 켰을 때 코어에서 오는 `9090`만 받는다([운영 화면 공개](#운영-화면-공개)를 켜면 ALB에서 오는 `3000` · `9090`이 더해진다). 앱 서브넷의 NAT를 거쳐 80 · 443으로 나가고, VPC 안에서는 아래 수집 포트와 코어의 `8080`으로만 나간다.

| 컨테이너 | EC2에서 여는 주소 | 메모리 상한 | 데이터 |
| --- | --- | --- | --- |
| Prometheus | `9090` (모든 인터페이스, 보안 그룹은 코어에만 열고 운영 화면을 공개하면 ALB에도 연다) | 640 MiB | `/srv/monitoring/prometheus`, 최대 15일 또는 8GB |
| Grafana | `127.0.0.1:3000` (운영 화면을 공개하면 모든 인터페이스의 `3000`) | 640 MiB | `/srv/monitoring/grafana` |
| Alertmanager | `127.0.0.1:9093` | 128 MiB | `/srv/monitoring/alertmanager` |

## 수집 대상 탐색

EC2의 systemd timer `aiops-discover-targets`가 1분마다 AWS에서 대상을 찾아 `/etc/monitoring/targets`에 Prometheus의 대상 파일을 쓴다. 컨테이너를 다시 시작하지 않아도 반영된다.

| 파일 | 대상 | 포트 | `target` 라벨 |
| --- | --- | --- | --- |
| `node.yml` | `MetricsTargets` 태그에 `node`가 있는 EC2 (`role` 라벨도 붙는다) | 9100 | `node:<역할>` |
| `postgres.yml` · `pgbouncer.yml` · `redis.yml` · `mongodb.yml` | 태그에 그 수집기가 있는 EC2 | 9187 · 9127 · 9121 · 9216 | `<이름>:main` |
| `nginx.yml` | 같음 | 9113 | `nginx:db-proxy` |
| `was.yml` | WAS ECS 서비스의 실행 중인 태스크 | 8081 | `ecs:was-api` |

- EC2는 이 배포의 VPC 안에서 [수집 대상 태그](../README.md#지표-수집기와-수집-대상-태그)로 찾는다. 멈춘 EC2도 대상에 남아 `up == 0`으로 보인다. 수집기를 켜지 않은 종류는 대상이 비어 `TargetsAbsent` 알림이 발화 상태로 남는다.
- AWS 조회가 실패하면 그 조회가 만드는 파일은 직전 내용을 유지하고 서비스가 실패로 끝난다. EC2와 ECS 조회는 서로 영향을 주지 않는다. `MetricsTargets`에 틀린 항목이 있으면 그 항목만 빠지고 역시 실패로 남는다. 이 실패를 알리는 알림은 없으므로 대상이 이상하면 `sudo journalctl -u aiops-discover-targets`를 본다.
- 모니터링 EC2는 WAS 배포를 기다리지 않고 만들어진다. WAS의 ECS 서비스가 아직 없으면 `list-tasks`가 실패해 `was.yml`이 갱신되지 않고 `aiops-discover-targets.service`가 실패로 남는다. 서비스가 생기면 다음 실행부터 저절로 풀리며, `systemctl status aiops-discover-targets.service`로 확인한다.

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

3. `core_image_digest`를 지정하면 Alertmanager가 [코어](core.md)로 알림을 보내도록 자동으로 설정되며, 이때 아래 두 입력은 null로 둔다(함께 주면 plan이 실패한다). 코어 없이 다른 웹훅을 쓰면 아래 두 입력이 모두 있을 때만 뜬다. 하나라도 null이면 컨테이너도 시크릿 읽기 권한도 만들지 않으며, Prometheus는 알림을 보낼 곳을 찾지 못한다는 오류를 로그에 남기면서 계속 동작한다. `terraform -chdir=env output observability`의 `alertmanager_enabled`로 확인한다.

   ```hcl
   alertmanager_webhook_url    = "http://10.42.0.10:8000/internal/v1/alerts"
   alertmanager_webhook_secret = { name = "aiops/example", key = "WEBHOOK_TOKEN" }
   ```

   주소는 user data에 남으므로 비밀을 넣지 않는다. 토큰은 Alertmanager가 시작할 때마다 EC2가 시크릿에서 그 키 하나만 꺼내 `/run/aiops-monitoring/alertmanager.env`(0600)로 넘긴다. 권한은 키 단위로 좁힐 수 없어 EC2의 역할은 그 시크릿 전체를 읽을 수 있다. Docker는 이 값을 컨테이너 설정(`/var/lib/docker/containers/<id>/config.v2.json`)에 평문으로 기록한다. 컨테이너가 도는 동안 루트 볼륨에 있고, 정상 종료하면 컨테이너와 함께 지워지지만 EC2나 Docker가 비정상 종료하면 꺼진 볼륨에 남는다. 토큰이 볼륨에 있는 동안 뜬 스냅샷에도 남는다. 루트 볼륨은 암호화되어 있고, EC2에서는 root만 이 파일이나 `docker inspect`로 토큰을 읽을 수 있다. 보안 그룹은 80 · 443, 수집 포트, 코어의 8080으로만 나가므로 다른 포트의 웹훅에는 닿지 않는다.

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

## 운영 화면 공개

`public_consoles_enabled = true`(기본값 false)면 기존 공개 ALB가 아래 주소를 연다. `core_image_digest`와 `was_release`가 있어야 하고 `was_https_enabled`가 false가 아니어야 한다.

| 주소 | 대상 | 로그인 |
| --- | --- | --- |
| `https://grafana.jihodoo.shop` | 모니터링 EC2의 3000 | Grafana 계정 `admin` |
| `https://prometheus.jihodoo.shop` | 모니터링 EC2의 9090 | **없음** |
| `https://core.jihodoo.shop` | 코어 EC2의 8080, GET만 | 코어 콘솔 계정 `admin` |

- **Prometheus는 로그인이 없다.** 인터넷의 누구나 전체 지표와 수집 대상의 내부 IP 목록을 볼 수 있다. 보호 없이 공개하기로 한 결정이며, 접근을 막으려면 값을 false로 되돌린다.
- 켜거나 끌 때 **모니터링 EC2가 교체되어** 지표 기록과 Grafana의 로컬 설정 · 암호가 새로 시작한다. 켠 뒤 위 [접속과 확인](#접속과-확인)의 방법으로 새 암호를 확인한다.
- `core.jihodoo.shop`의 GET이 아닌 요청은 ALB의 기본 동작에 따라 WAS로 간다. 코어에는 닿지 않는다.
- HTTP(80) 요청은 같은 호스트의 HTTPS로 보낸다. 인증서는 `*.jihodoo.shop`을 덮는 기존 것을 쓴다.
- 배포 키 권한은 [배포 문서](deployment.md#운영-화면-공개-선행-조건)를 본다.

## 부팅 실패와 교체

- 준비 게이트가 없어 부팅이 실패해도 apply는 성공한다. 적용한 뒤 위 방법으로 Grafana와 Prometheus가 열리는지 확인한다. 안 되면 `sudo tail -n 80 /var/log/cloud-init-output.log`와 `sudo journalctl -u aiops-prometheus`(또는 `aiops-grafana`, `aiops-alertmanager`)를 본다.
- 부팅 중에 실패했다면 원인을 고친 뒤 EC2를 종료하고 다시 적용한다. 컨테이너가 죽는 것은 systemd가 10초마다 다시 시작한다.
- 다이제스트나 웹훅 입력, 탐색 스크립트를 바꾸거나 코어 또는 WAS 배포를 처음 켜고 끄면 EC2가 교체된다. 사설 IP는 별도 네트워크 인터페이스에 있어 유지되지만, 지표 기록과 Grafana의 로컬 설정 · 암호는 루트 볼륨과 함께 지워지고 새로 시작한다. 재부팅에는 남는다.
