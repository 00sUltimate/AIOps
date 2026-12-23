# 코어 (infcore)

기본 AZ의 App private 서브넷에 있는 EC2 한 대(`t3.small`)가 AIOps-Agent의 `tripadvisor/infcore` 이미지를 ECR에서 다이제스트로 받아 실행한다. Alertmanager가 웹훅으로 알림을 보내면 코어가 Prometheus를 다시 조회해 판단하고 MongoDB에 기록한다.

| 방향 | 포트 | 용도 |
| --- | --- | --- |
| 모니터링 EC2 → 코어 | 8080 | 웹훅 `POST /internal/v1/alerts`, 조회 API와 콘솔 |
| 코어 → 모니터링 EC2 | 9090 | Prometheus 조회 |
| 코어 → MongoDB | 27017 | 이벤트 · 판단 기록 |
| 코어 → 외부 (NAT) | 80 · 443 | 부팅, AWS API, LLM 게이트웨이 |

들어오는 규칙은 첫 행 하나뿐이다. [`public_consoles_enabled`](was-monitoring.md#운영-화면-공개)를 켜면 ALB에서 오는 8080이 더해지고, 콘솔과 조회 API가 `https://core.jihodoo.shop`에 GET만 열린다(계정 `admin` 로그인). 데이터는 모두 MongoDB에 있어 EC2가 교체돼도 남는다.

## 켜기

1. AWS 관리자가 [배포 문서](deployment.md#코어-선행-조건)의 이미지 · 시크릿 · 권한을 준비한다.
2. 배포 입력(`TFVARS_JSON` 또는 `env/terraform.tfvars`)에 다이제스트를 넣는다. `alertmanager_webhook_url`과 `alertmanager_webhook_secret`은 지우거나 null로 둔다. 주소와 토큰은 코어 것으로 자동으로 채워진다.

   ```hcl
   core_image_digest = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
   core_llm          = { base_url = "https://gateway.example/v1", model = "example-model" } # 선택
   ```

3. 계획을 확인한다. `module.core[0]`, `core_actions` · `core_scaling` 정책, `core` 보안 그룹과 규칙이 생긴다. **모니터링 EC2가 교체되어 지표 기록과 Grafana의 로컬 설정 · 암호가 새로 시작한다**(처음 켜거나 끌 때, `core_secret_name`을 바꿀 때). WAS · DB · Redis · Nginx · MongoDB EC2는 교체되지 않아야 한다.

- `core_mode`의 기본값은 `DRY_RUN`이다. 판단 기록을 확인하기 전에는 `AUTO`로 바꾸지 않는다.
- 조치 권한은 `core_mode`와 무관하게 붙는다. `DRY_RUN` · `OFF`에서도 코어 EC2의 역할은 WAS 서비스와 아래 복제본 그룹을 조정할 권한을 가진다.
- WAS 태스크 수는 [서비스 오토 스케일링](deployment.md#was-호스트의-확장과-스팟)이 1~4개 사이에서 바꾼다. 코어는 최대치에 닿은 채 부하가 이어질 때 최대치만 올리며, 절대 상한은 `AIOPS_ECS_MAX_COUNT`(6 = 호스트당 태스크 2개 × `scale-out` 최대 3대)다. 이 상한은 코어가 지키는 값이고 IAM은 숫자를 제한하지 못한다.
- 최대치 조정 권한은 `core-scaling` 정책에 따로 있다. `application-autoscaling:RegisterScalableTarget`은 이 서비스의 대상 ARN 하나로 한정하고, 리소스 수준 제한이 없는 `application-autoscaling:DescribeScalableTargets`만 `*`다. 대상의 ARN은 AWS가 만들 때 정하므로 첫 계획에는 정책 내용이 `known after apply`로 나오고, WAS 서비스가 안정된 뒤에 붙는다.
- 모니터링 EC2의 역할은 웹훅 토큰뿐 아니라 코어 시크릿 전체를 읽을 수 있다. IAM은 시크릿의 키 단위로 권한을 좁히지 못한다.
- 코어 EC2에는 지표 수집기가 없어 EC2나 코어가 멈춰도 알림이 오지 않는다.
- `core_llm`이 null이면 LLM을 부르지 않고 모든 판단을 `NO_ACTION`으로 기록한다.
- WAS 배포를 켜지 않았으면 ECS 대상과 권한 없이 뜬다. WAS를 켜면 코어 EC2가 교체된다.
- `data_replicas`에 넣은 계층은 코어가 복제본 대기 노드의 ASG 이름(`AIOPS_ASG_NAMES`, `AIOPS_POSTGRES_ASG_NAME` · `AIOPS_REDIS_ASG_NAME` · `AIOPS_MONGODB_ASG_NAME`)과 그 ASG의 원하는 수를 바꿀 권한(`autoscaling:SetDesiredCapacity`)을 받는다. 이름이 비어 있는 계층의 조정은 코어가 막고 기록한다. 목록을 바꾸면 코어 EC2가 교체된다.
- 코어는 `AUTO`에서 복제본 노드를 0대에서 1대로 늘리고, 최신 코어(AIOps-Agent `24ec62f` 이후)는 한가한 상태가 이어지면 다시 0대로 내릴 수 있다. 그 계층의 축소 후보 알림이 울리고 축소 규칙(두 노드의 CPU 합 등)을 모두 만족할 때만 내리며, 사람이 올려 둔 노드도 대상이다. 옛 코어는 늘리기만 한다. 사람이 직접 내리는 방법은 계층별 절에 있다([PostgreSQL](deployment.md#postgresql-복제본) · [Redis](deployment.md#redis-복제본) · [MongoDB](deployment.md#mongodb-비투표-멤버)).
- `autoscaling:UpdateAutoScalingGroup` · `autoscaling:TerminateInstanceInAutoScalingGroup` · `ec2:RebootInstances` 권한은 주지 않는다. 코어가 복제본 노드의 재부팅을 실행하려 하면 IAM이 거부한다.

## 확인

코어 EC2에는 Session Manager 접속 권한이 없다. 아래 명령은 모두 [모니터링 EC2의 세션 셸](was-monitoring.md#접속과-확인)에서 실행한다.

1. 웹훅의 주소 · 토큰 · 보안 그룹을 확인한다. `202`가 나와야 한다. `401`이면 두 EC2가 읽은 토큰이 다르고, 시간 초과면 코어나 보안 그룹을 본다.

   ```bash
   sudo bash <<'SH'
   env=/run/aiops-monitoring/alertmanager.env
   sed -n 's/^AIOPS_WEBHOOK_TOKEN=/Authorization: Bearer /p' $env |
     curl -sS -o /dev/null -w '%{http_code}\n' --max-time 10 -H @- -H 'Content-Type: application/json' \
       -d '{"alerts":[{"status":"firing","labels":{"alertname":"CoreWiringTest","target":"test"}}]}' \
       "$(sed -n 's/^AIOPS_WEBHOOK_URL=//p' $env)"
   SH
   ```

2. Alertmanager를 거친 전송을 확인한다. 약 10초 뒤 `alertmanager_notifications_total`이 늘고 `alertmanager_notifications_failed_total`이 0이어야 한다.

   ```bash
   sudo docker exec alertmanager amtool alert add alertname=CoreWiringTest target=test --alertmanager.url=http://127.0.0.1:9093
   sleep 15
   curl -s http://127.0.0.1:9093/metrics | grep 'alertmanager_notifications.*integration="webhook"'
   ```

3. 판단 기록을 확인한다. **시험 알림만으로는 기록이 생기지 않는다.** 위의 `target=test`는 코어가 모르는 대상이라 무시된다. 정책에 있는 대상(예: `ecs:was-api`)이라도 코어가 Prometheus를 다시 조회해 임계를 넘은 경우에만 이벤트를 만든다. 실제로 임계를 넘는 지표가 있을 때 아래로 조회한다. 비밀번호는 시크릿의 `AIOPS_CONSOLE_PASSWORD`이고 curl이 물어본다. `<코어 주소>`는 `terraform -chdir=env output core`의 `host`다.

   ```bash
   curl -sS -u admin 'http://<코어 주소>:8080/api/v1/aiops/decisions?hours=1'
   ```

1번과 2번은 로컬에서 웹훅을 흉내 낸 서버로 실행해 봤고(2번은 DockerSource의 Alertmanager 이미지), 3번은 실행해 보지 않았다. 셋 다 AWS에 배포한 코어로는 아직 확인하지 않았다.

## 비밀값 교체와 부팅 실패

- 코어 시크릿 값을 바꾸면 `core_boot_generation`을 1 올려 적용한다. 코어 EC2만 교체되고 사설 IP는 유지된다. 교체되는 동안 알림을 받지 못한다.
- `AIOPS_WEBHOOK_TOKEN`을 바꿨으면 모니터링 EC2에서 `sudo systemctl restart aiops-alertmanager`도 실행한다. Alertmanager는 시작할 때만 토큰을 읽는다.
- `MONGO_CORE_PASSWORD`는 `aiops/data`와 코어 시크릿을 함께 바꾸고 `mongodb_boot_generation`과 `core_boot_generation`을 같은 적용에서 올린다. 코어는 MongoDB가 준비된 뒤에 교체된다.
- 부팅이 실패하면 apply가 `FAIL <단계>`로 끝난다. 모니터링 EC2는 영향받지 않는다. `secret`이면 시크릿의 키를, `ready`이면 MongoDB 계정이 `aiops/data`와 같은지와 `AIOPS_*` 값을 먼저 본다. 고친 뒤 `core_boot_generation`을 1 올려 다시 적용한다. 자세한 로그는 EC2의 `/var/log/aiops-storage.log`에 있지만 지금은 접속 경로가 없다.
