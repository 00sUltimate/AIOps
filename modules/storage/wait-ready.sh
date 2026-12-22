#!/bin/bash
# Waits until each storage host prints its READY line on the serial console (see bootstrap.sh.tftpl).
# Environment: REGION, HOSTS ("role=instance-id" separated by spaces).
set -Eeuo pipefail

deadline=$((SECONDS + 900))
pending=$HOSTS
while :; do
  waiting=""
  for host in $pending; do
    role=${host%%=*}
    id=${host#*=}
    console=$(aws ec2 get-console-output --region "$REGION" --instance-id "$id" --latest --query Output --output text)
    if failed=$(grep -m 1 -o "AIOPS-STORAGE $role FAIL [a-z]*" <<<"$console"); then
      echo "Storage $role ($id) failed in phase ${failed##* }. See /var/log/aiops-storage.log on the host." >&2
      exit 1
    fi
    if grep -q "AIOPS-STORAGE $role READY" <<<"$console"; then
      echo "Storage $role ($id) is ready"
    else
      waiting="$waiting $host"
    fi
  done
  if [ -z "$waiting" ]; then
    exit 0
  fi
  if ((SECONDS >= deadline)); then
    echo "Timed out after 15 minutes waiting for storage:$waiting" >&2
    exit 1
  fi
  pending=$waiting
  sleep 15
done
