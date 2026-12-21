#!/bin/bash
set -eu

# NLB can fail open when every target is unhealthy. Do not expose a standby pool.
is_primary() {
  local code
  code=$(curl -s --max-time 2 --noproxy '*' -o /dev/null -w '%{http_code}' http://127.0.0.1:8008/primary) &&
    [[ "$code" == 200 ]]
}

until is_primary; do sleep 2; done
PATH=/usr/local/bin:/usr/sbin:/usr/bin:/bin
pgbouncer /run/postgres-ha/pgbouncer.ini &
pool=$!
while kill -0 "$pool" 2>/dev/null; do
  if ! is_primary; then
    # A background child may inherit SIGQUIT ignored. Bound the drain on demotion.
    kill -TERM "$pool" || true
    sleep 1
    if kill -0 "$pool" 2>/dev/null; then kill -KILL "$pool" || true; fi
    break
  fi
  sleep 2
done
wait "$pool"
