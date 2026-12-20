phase=source
mkdir -p /root/build /root/export
cd /root/build
printf %s '@SOURCE@' | base64 -d | tar xzp
# Windows Git may convert checkout text even in an archive. Keep executable scripts usable by non-root users.
find . -type f -exec sed -i 's/\r$//' {} +
chmod 755 */*.sh
images=()
for image in postgres pgbouncer redis nginx mongodb; do
    phase="build-$image"
    mark BUILD "$image"
    if ! timeout 240 docker build -t "smoke/$image" "$image" >build.log 2>&1; then
        # Only report known error classes. Never forward raw build logs to the console.
        reason=$(grep -Eio 'not found|manifest unknown|too many requests|timeout|rate limit|no such package|network unreachable|certificate|no space left' build.log | tail -1 || :)
        mark FAIL "$phase" "$reason"
        exit 1
    fi
    images+=("smoke/$image")
done

phase=export
cd /root/export
docker save -o images.tar "${images[@]}"
sha256sum images.tar >images.sha256
# Keep serving the image bundle until teardown so the data host can be retried without another build.
nohup python3 -m http.server 8088 --directory /root/export </dev/null &
mark EXPORTED

phase=client
# Check startup and auth rejection from the application subnet without sharing DB secrets.
probe() {
    for port in 6432 5432; do
        docker run --rm --pull never --entrypoint pg_isready smoke/postgres \
            -h "$peer" -p "$port" -U tripapp -d tripadvisor -t 3 || return 1
    done
    timeout 10 docker run --rm --pull never --entrypoint redis-cli smoke/redis \
        -h "$peer" ping 2>&1 | grep -q NOAUTH
}
for attempt in {1..100}; do
    if probe; then
        mark PASS app
        exit 0
    fi
    sleep 3
done
mark FAIL client
exit 1
