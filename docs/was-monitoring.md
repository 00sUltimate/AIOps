# WAS 모니터링

Blackbox Exporter가 공개 ALB 주소의 `app_health_path`(팀 WAS는 `/healthz`, 임시 WAS는 `/health`)에 GET 요청을 보낸다. Prometheus가 15초 간격으로 검사 결과를 수집하고, Grafana가 이를 `WAS Health` 대시보드에 표시한다. 세 도구는 기본 AZ의 App private 서브넷에 있는 한 EC2에서 Docker로 실행된다. 모니터링 EC2는 공인 IP나 인바운드 규칙을 사용하지 않는다. 앱 서브넷의 기존 NAT를 통해 패키지와 이미지를 받고, AWS Systems Manager와 ALB에 연결한다.

## 처음 켜기

1. [Compute 첫 배포](../README.md#compute-첫-배포)를 완료하고 WAS의 ALB 주소에서 설정한 상태 검사 경로가 HTTP 200을 반환하는지 확인한다.
2. `env/terraform.tfvars`에 `observability_enabled = true`를 추가한다. 기본값은 `false`다. 루트에서 `terraform -chdir=env plan`의 변경 내용을 확인한 뒤 적용한다. `terraform -chdir=env output -json observability`에 모니터링 EC2 ID와 검사 URL이 출력된다.
3. AWS CLI와 Session Manager 플러그인이 설치된 PC에서 프로젝트 AWS 프로필을 사용한다. 팀원의 IAM 권한에는 모니터링 EC2에서 세션을 시작하고 포트 전달 문서를 사용할 수 있는 권한이 있어야 한다.

## 접속과 확인

프로젝트 리전이 서울인 경우 Windows PowerShell에서 아래처럼 Session Manager를 시작한다.

```powershell
$monitoring = terraform -chdir=env output -json observability | ConvertFrom-Json
aws ssm start-session --region ap-northeast-2 --target $monitoring.instance_id
```

EC2의 세션 셸에서 `sudo cat /opt/aiops-monitoring/grafana-admin-password`로 첫 로그인 암호를 확인한다. 이 값은 EC2에서 생성한다. 첫 부팅이 아직 끝나지 않았다면 `sudo tail -n 80 /var/log/cloud-init-output.log`에서 설치 상태를 확인한다. 셸에서 나온 뒤 포트 전달을 시작하고, 명령을 실행한 채 브라우저에서 `http://localhost:3000`에 접속해 사용자 `admin`으로 로그인한다.

```powershell
aws ssm start-session --region ap-northeast-2 --target $monitoring.instance_id --document-name AWS-StartPortForwardingSession --parameters 'portNumber=3000,localPortNumber=3000'
```

Grafana에서 `AIOps` 폴더의 `WAS Health`를 열어 다음 항목을 확인한다. 첫 점검은 컨테이너가 시작되고 Prometheus가 한 번 수집한 뒤 표시된다.

| 패널 | 해석 |
| --- | --- |
| WAS health check | `Healthy`는 ALB를 통한 HTTP 200, `Failed`는 응답 실패 또는 200 이외 응답 |
| Exporter scrape | `Unavailable`이면 Prometheus가 Blackbox Exporter의 검사 결과를 수집하지 못한 상태 |
| WAS health response time | 성공한 검사에 걸린 시간(초) |
| WAS probe history | 시간에 따라 성공(1)과 실패(0)가 바뀐 시점 |

테스트 환경에서 임시 WAS가 정상일 때와 응답하지 않을 때를 비교한다. WAS가 응답하지 않아도 Exporter가 정상이라면 `WAS health check`만 실패로 표시된다. 알림과 DB 지표는 후속 단계에서 다룬다.

Prometheus 데이터는 최대 7일 또는 2GB까지 보관한다. 모니터링 EC2를 재부팅하면 Docker 볼륨은 남고, EC2를 교체하면 인스턴스에 저장된 기록과 Grafana의 로컬 설정은 새로 시작한다.
