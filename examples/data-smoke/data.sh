phase=transfer
mkdir -p /root/import
cd /root/import
until curl -fsS --connect-timeout 3 --max-time 5 "http://$peer:8088/images.sha256" -o images.sha256; do
    sleep 4
done
curl -fsS --max-time 180 "http://$peer:8088/images.tar" -o images.tar
sha256sum -c images.sha256
docker load -i images.tar
mark IMPORTED

phase=secrets
secret() { openssl rand -hex 24; }
POSTGRES_PASSWORD=$(secret)
REPLICATION_PASSWORD=$(secret)
APP_DB_PASSWORD=$(secret)
MONITOR_DB_PASSWORD=$(secret)
PGBOUNCER_STATS_PASSWORD=$(secret)
REDIS_PASSWORD=$(secret)
MONGO_INITDB_ROOT_PASSWORD=$(secret)
MONGO_MONITOR_PASSWORD=$(secret)
openssl rand -base64 512 >mongo-keyfile
export POSTGRES_PASSWORD REPLICATION_PASSWORD APP_DB_PASSWORD MONITOR_DB_PASSWORD
export PGBOUNCER_STATS_PASSWORD REDIS_PASSWORD MONGO_INITDB_ROOT_PASSWORD MONGO_MONITOR_PASSWORD
export PGBOUNCER_DB_PASSWORD="$APP_DB_PASSWORD" PGPASSWORD="$APP_DB_PASSWORD" REDISCLI_AUTH="$REDIS_PASSWORD"

docker network create db
run() { docker run -d --pull never --network db "$@"; }
retry() {
    for attempt in {1..45}; do
        if "$@"; then return 0; fi
        if (( attempt == 5 )); then
            mark WAIT "$phase"
            docker ps -a --format '{{.Names}} {{.State}}' | while read -r name state; do
                mark CONTAINER "$name" "$state"
            done
        fi
        sleep 2
    done
    return 1
}
sql() {
    docker exec -e PGPASSWORD postgres-primary psql -XAtqw -v ON_ERROR_STOP=1 \
        -U tripapp -d tripadvisor -h "$1" -p "$2" -c "$3"
}

phase=primary
run --name postgres-primary -e PG_ROLE=primary -e POSTGRES_USER=postgres -e POSTGRES_DB=tripadvisor \
    -e POSTGRES_PASSWORD -e REPLICATION_USER=replicator -e REPLICATION_PASSWORD \
    -e APP_DB_USER=tripapp -e APP_DB_PASSWORD -e MONITOR_DB_USER=pgmonitor -e MONITOR_DB_PASSWORD smoke/postgres
retry sql postgres-primary 5432 'SELECT 1'
run --name replica -e PG_ROLE=replica -e PRIMARY_HOST=postgres-primary \
    -e REPLICATION_USER=replicator -e REPLICATION_PASSWORD smoke/postgres

phase=proxy
run --name pgbouncer -e PGBOUNCER_DB_HOST=postgres-primary -e PGBOUNCER_DB_NAME=tripadvisor \
    -e PGBOUNCER_DB_USER=tripapp -e PGBOUNCER_DB_PASSWORD -e PGBOUNCER_STATS_USER=stats \
    -e PGBOUNCER_STATS_PASSWORD smoke/pgbouncer
run --name redis -e REDIS_PASSWORD -e REDIS_MAXMEMORY=128mb smoke/redis
run --name nginx -p 6432:6432 -p 5432:5432 -p 6379:6379 -e PGBOUNCER_UPSTREAM=pgbouncer:6432 \
    -e POSTGRES_UPSTREAM=postgres-primary:5432 -e REDIS_UPSTREAM=redis:6379 smoke/nginx
retry sql nginx 6432 'SELECT 1'
sql nginx 6432 'CREATE TABLE smoke (id int primary key); INSERT INTO smoke VALUES (42)'
test "$(sql nginx 5432 'SELECT id FROM smoke')" = 42
mark OK postgres-pgbouncer
phase=replication
replicated() { test "$(sql replica 5432 'SELECT id FROM smoke WHERE pg_is_in_recovery()')" = 42; }
retry replicated
mark OK replica

phase=redis
cache() { docker exec -e REDISCLI_AUTH redis redis-cli -h nginx --raw "$@"; }
test "$(cache SET smoke 42 EX 60)" = OK
test "$(cache GET smoke)" = 42
test "$(cache TTL smoke)" -gt 0
mark OK redis

phase=mongo-start
mongo_env=(-e MONGO_REPLSET=rs0 -e MONGO_INITDB_ROOT_USERNAME=admin -e MONGO_INITDB_ROOT_PASSWORD)
run --name mongo "${mongo_env[@]}" \
    -v "$PWD/mongo-keyfile:/run/secrets/mongo-keyfile:ro" smoke/mongodb
# Use the same separate init process as DockerSource compose. Wait for the network-facing mongod,
# since the official entrypoint first starts a temporary server on loopback.
mongo_client() {
    docker run --rm --pull never --network db "${mongo_env[@]}" \
        -e MONGO_MONITOR_USER=monitor -e MONGO_MONITOR_PASSWORD -e MONGO_RS_MEMBERS=mongo:27017 \
        --entrypoint "$1" smoke/mongodb "${@:2}"
}
mongo_ready() {
    if ! docker inspect -f '{{.State.Running}}' mongo | grep -qx true; then
        reason=$(docker logs mongo 2>&1 | grep -Eio 'keyfile|invalid argument|permission denied|AVX|operation not permitted|not found|read-only file system|bad format|invalid path|invalid security configuration|out of memory' | tail -3 | tr '\n' ' ' || :)
        mark FAIL mongo-exit "$(docker inspect -f '{{.State.ExitCode}}' mongo)" "$reason"
        exit 1
    fi
    mongo_client mongosh --host mongo --quiet --eval 'if (!db.adminCommand({ping:1}).ok) quit(1)'
}
retry mongo_ready
phase=mongo-init
for attempt in 1 2 3; do
    if mongo_client rs-init.sh >init.log 2>&1; then break; fi
    reason=$(grep -Eio 'Authentication failed|Unauthorized|not authorized|not primary|not yet initialized|does not exist|not found|not reachable|timed out|ECONNREFUSED|Mongo[A-Za-z]*Error|TypeError|SyntaxError|permission denied' init.log | tail -2 | tr '\n' ' ' || :)
    mark RETRY mongo-init "$reason"
    if (( attempt == 3 )); then mark FAIL mongo-init; exit 1; fi
    sleep 4
done
phase=mongo-write
mongo_client mongosh --host mongo --quiet --eval '
    db.getSiblingDB("admin").auth(process.env.MONGO_INITDB_ROOT_USERNAME, process.env.MONGO_INITDB_ROOT_PASSWORD);
    if (!db.hello().isWritablePrimary) quit(2);
    const t = db.getSiblingDB("tripadvisor").smoke;
    t.insertOne({_id: 42});
    if (t.countDocuments({_id: 42}) !== 1) quit(3);'
mark OK mongo
mark PASS data
