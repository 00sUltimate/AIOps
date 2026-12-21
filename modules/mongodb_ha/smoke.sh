#!/bin/bash
# Use an isolated, disposable mongo:7.0 Linux container. Never contact an external server.
set -euo pipefail
umask 077
base=$(mktemp -d)
cd "$base"
export HOME="$base"
export MONGOSH_DISABLE_TELEMETRY=1
ports=(27117 27118 27119)
members='["localhost:27117","localhost:27118","localhost:27119"]'
openssl rand -base64 512 >keyfile
auth=$(printf '{"admin":"%s","monitor":"%s","logger":"%s"}' "$(openssl rand -hex 24)" "$(openssl rand -hex 24)" "$(openssl rand -hex 24)")
start_node() {
    local i=$1
    mkdir -p "db$i"
    mongod --fork --replSet rs0 --keyFile "$base/keyfile" --port "${ports[$i]}" \
        --bind_ip 127.0.0.1 --dbpath "$base/db$i" --wiredTigerCacheSizeGB 0.25 \
        --pidfilepath "$base/pid$i" --logpath "$base/mongo$i.log" --logappend >/dev/null
}
stop_node() {
    local i=$1 pid
    pid=$(cat "pid$i")
    [[ "$pid" =~ ^[0-9]+$ && "$(cat "/proc/$pid/comm")" == mongod ]]
    kill -KILL "$pid"
}
init_node() {
    MONGO_HA_CONFIG="$base/config$1.json" mongosh --nodb --quiet --file /test/init.js
}
for i in 0 1 2; do
    printf '{"members":%s,"position":%d,"auth":%s}' "$members" "$i" "$auth" >"config$i.json"
    start_node "$i"
done

# The real hosts retry independently via systemd.
for i in 0 1 2; do
    (
        for attempt in {1..25}; do
            if init_node "$i" >"init$i.log"; then exit 0; fi
            sleep 1
        done
        cat "init$i.log"
        exit 1
    ) &
    workers[$i]=$!
done
for worker in "${workers[@]}"; do wait "$worker"; done
echo "PASS Replica Set initialization and authenticated member startup"

mongosh --nodb --quiet --file /test/smoke.js &
driver=$!
for attempt in {1..480}; do
    if ! kill -0 "$driver" 2>/dev/null; then
        wait "$driver"
        for i in 0 1 2; do init_node "$i"; done
        echo "PASS repeated bootstrap on recovered members"
        exit 0
    fi
    if [[ -f request ]]; then
        read -r operation index <request
        [[ "$index" =~ ^[012]$ ]]
        case "$operation" in
            stop) stop_node "$index" ;;
            start) start_node "$index" ;;
            *) exit 1 ;;
        esac
        mv request done
    fi
    sleep 0.25
done
echo 'Driver did not finish within the test window' >&2
exit 1
