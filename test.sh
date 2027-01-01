#!/bin/bash
#
# Smoke test: starts the image, then checks that NRPE boots and answers.
#
# Usage: ./test.sh [image]
#   image  Image to test. If omitted, the image is built from this directory.
#
# Requires a running Docker daemon with its socket at /var/run/docker.sock.

set -u

cd "$(dirname "$0")" || exit 1

IMAGE="${1:-}"
NAME="nrpe-test-$$"
CLIENT="${NAME}-client"
# Named like the containers of a GitLab Runner, and one that only looks similar
HASH="0123456789abcdef0123456789abcdef"
JOB="runner-test$$-project-1-concurrent-0-$HASH-build"
CACHE="runner-test$$-cache-$HASH-set-permission-0123456789abcdef"
OTHER="runner-test$$-cache-server"
NAGIOS_SERVER="192.0.2.10"
PLUGIN_DIR="/usr/lib/monitoring-plugins"
# check_nrpe is not part of the image, so it runs from a throwaway container
# built on the same base image as the Dockerfile.
CLIENT_IMAGE="$(sed -n 's/^FROM[[:space:]]*//p' Dockerfile | head -1)"

# Plugins that are known not to load in the image (space separated). They are
# reported but do not fail the run.
KNOWN_BROKEN=""

failures=0

pass() { echo "PASS  $1"; }
fail() {
    echo "FAIL  $1"
    [ -n "${2:-}" ] && echo "$2" | sed 's/^/      /'
    failures=$((failures + 1))
}

cleanup() {
    docker rm -f "$CLIENT" "$NAME" "$JOB" "$CACHE" "$OTHER" >/dev/null 2>&1
}
trap cleanup EXIT

nrpe() {
    docker exec "$CLIENT" /usr/lib/nagios/plugins/check_nrpe -H 127.0.0.1 "$@" 2>&1
}

# Runs a command through NRPE and expects exit code 0.
expect_ok() {
    local label="$1"
    shift
    local out
    if out=$(nrpe "$@"); then
        pass "$label"
    else
        fail "$label" "$out"
    fi
}

if [ -z "$IMAGE" ]; then
    IMAGE="nrpe:test"
    echo "Building $IMAGE"
    docker build -q -t "$IMAGE" . >/dev/null || { echo "FAIL  image build"; exit 1; }
fi
echo "Testing $IMAGE"

# 1. Container starts and stays up
docker run -d --name "$NAME" \
    -e NAGIOS_SERVER="$NAGIOS_SERVER" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    "$IMAGE" >/dev/null || { echo "FAIL  container start"; exit 1; }

docker run -d --name "$CLIENT" --network "container:$NAME" \
    "$CLIENT_IMAGE" sleep 600 >/dev/null \
    && docker exec "$CLIENT" apk add --no-cache -q nrpe-plugin \
    || { echo "FAIL  could not set up the check_nrpe client container"; exit 1; }

# 2. NRPE responds (wait up to 30 seconds for it to boot)
version=""
for _ in $(seq 1 30); do
    version=$(nrpe) && break
    sleep 1
done
case "$version" in
    "NRPE v"*) pass "NRPE responds ($version)" ;;
    *) fail "NRPE responds" "$version"$'\n'"$(docker logs "$NAME" 2>&1 | tail -20)" ;;
esac

if [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = "true" ]; then
    pass "container is still running"
else
    fail "container is still running" "$(docker logs "$NAME" 2>&1 | tail -20)"
fi

# The image's HEALTHCHECK reports healthy (wait up to 60 seconds)
health=""
for _ in $(seq 1 60); do
    health=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$NAME" 2>&1)
    [ "$health" = "healthy" ] && break
    [ "$health" = "none" ] && break
    sleep 1
done
if [ "$health" = "healthy" ]; then
    pass "healthcheck reports healthy"
else
    fail "healthcheck reports healthy" "status: $health"$'\n'"$(docker inspect -f '{{range .State.Health.Log}}{{.Output}}{{end}}' "$NAME" 2>&1 | tail -5)"
fi

# 3. Commands run end to end with arguments
expect_ok "check_load via NRPE" -c check_load -a "-w 1000,1000,1000 -c 2000,2000,2000"
expect_ok "check_memory via NRPE" -c check_memory -a "-w 99 -c 100"

# 4. Commands that go through sudo work
expect_ok "check_docker via NRPE (sudo)" -c check_docker -a "--status running --containers $NAME"
# The fixed-argument variants answer; whether the host's other containers are
# all well is not this test's business, so only a readable answer is asked for.
for c in check_docker_health check_docker_status; do
    out=$(nrpe -c "$c")
    case "$out" in
        OK*|WARNING*|CRITICAL*) pass "$c via NRPE answers" ;;
        *) fail "$c via NRPE answers" "$out" ;;
    esac
done

# Stopped containers of a GitLab Runner are left out, any other is reported
for c in "$JOB" "$CACHE" "$OTHER"; do
    docker create --name "$c" "$CLIENT_IMAGE" true >/dev/null || fail "create $c"
done
out=$(nrpe -c check_docker_status)
case "$out" in
    *"$JOB"*|*"$CACHE"*) fail "check_docker_status leaves out GitLab Runner containers" "$out" ;;
    *"$OTHER"*) pass "check_docker_status leaves out GitLab Runner containers" ;;
    *) fail "check_docker_status reports other stopped containers" "$out" ;;
esac

# check_container_updates reaches Docker through nsenter, which needs the
# host's namespaces: a stand-in lists the three names instead
out=$(docker exec -e DEBUG=1 -e NAMES="$JOB $CACHE $OTHER" "$NAME" sh -c '
    mkdir -p /tmp/stub
    printf "%s\n" "#!/bin/sh" "case \"\$*\" in *\"ps --format\"*) for n in \$NAMES; do printf \"%s\\tid\\timage\\n\" \"\$n\"; done ;; esac" > /tmp/stub/nsenter
    chmod +x /tmp/stub/nsenter
    PATH=/tmp/stub:$PATH '"$PLUGIN_DIR"'/check_container_updates' 2>&1)
case "$out" in
    *"$JOB"*|*"$CACHE"*) fail "check_container_updates leaves out GitLab Runner containers" "$out" ;;
    *"$OTHER"*) pass "check_container_updates leaves out GitLab Runner containers" ;;
    *) fail "check_container_updates looks at other containers" "$out" ;;
esac

# With a login file mounted, the images of that registry are looked up with it
# and no others; the temporary auth file is gone afterwards. Stand-ins for
# nsenter (Docker of the host) and skopeo record what they are asked.
docker exec -i "$NAME" sh -c 'mkdir -p /tmp/stub2 && cat > /tmp/stub2/nsenter && chmod +x /tmp/stub2/nsenter' <<'STUB'
#!/bin/sh
case "$*" in
    *"ps --format"*) printf 'one\tid1\tregistry.example/test/app:1\ntwo\tid2\tother/app:2\n' ;;
    *RepoDigests*) echo "x@sha256:aaaa" ;;
    *"{{.Image}}"*) echo "sha256:img" ;;
esac
STUB
docker exec -i "$NAME" sh -c 'cat > /tmp/stub2/skopeo && chmod +x /tmp/stub2/skopeo' <<'STUB'
#!/bin/sh
echo "$*" >> /tmp/stub2/skopeo.log
while [ $# -gt 0 ]; do
    [ "$1" = "--authfile" ] && cat "$2" >> /tmp/stub2/auth.log
    shift
done
echo '{"Digest":"sha256:aaaa","Created":"2020-01-01T00:00:00Z"}'
STUB
out=$(docker exec -e REGISTRY_CREDS_FILE=/tmp/stub2/creds "$NAME" sh -c '
    echo "registry.example user:secret" > /tmp/stub2/creds
    PATH=/tmp/stub2:$PATH '"$PLUGIN_DIR"'/check_container_updates
    echo "--- log"; cat /tmp/stub2/skopeo.log
    echo "--- auth"; cat /tmp/stub2/auth.log
    echo "--- left"; find /tmp -maxdepth 1 -name "tmp.*"' 2>&1)
log_of() { printf '%s\n' "$out" | sed -n '/^--- log/,/^--- auth/p'; }
if log_of | grep 'registry.example/test/app:1' | grep -q -- '--authfile' \
    && ! log_of | grep 'other/app:2' | grep -q -- '--authfile'; then
    pass "check_container_updates sends the login to its own registry only"
else
    fail "check_container_updates sends the login to its own registry only" "$out"
fi
case "$out" in
    *'"auth":"dXNlcjpzZWNyZXQ="'*) pass "check_container_updates writes the login into the auth file" ;;
    *) fail "check_container_updates writes the login into the auth file" "$out" ;;
esac
case "$(printf '%s\n' "$out" | sed -n '/^--- left/,$p')" in
    *"/tmp/tmp."*) fail "check_container_updates removes its auth file" "$out" ;;
    *) pass "check_container_updates removes its auth file" ;;
esac

# 5. NAGIOS_SERVER is applied to allowed_hosts
allowed=$(docker exec "$NAME" grep '^allowed_hosts=' /etc/nrpe.cfg 2>&1)
if [ "$allowed" = "allowed_hosts=127.0.0.1,$NAGIOS_SERVER" ]; then
    pass "NAGIOS_SERVER applied to allowed_hosts"
else
    fail "NAGIOS_SERVER applied to allowed_hosts" "$allowed"
fi

# 6. Every custom plugin loads with its interpreter and libraries
for plugin in check_*; do
    path="$PLUGIN_DIR/$plugin"
    case "$(head -1 "$plugin")" in
        *perl*)       cmd="perl -c $path" ;;
        *bash*|*/sh*) cmd="bash -n $path" ;;
        *)            cmd="$path --help" ;;
    esac
    if out=$(docker exec "$NAME" sh -c "$cmd" 2>&1); then
        pass "$plugin loads"
    elif echo " $KNOWN_BROKEN " | grep -q " $plugin "; then
        echo "SKIP  $plugin loads (known broken)"
    else
        fail "$plugin loads" "$(echo "$out" | head -5)"
    fi
done

echo
if [ "$failures" -gt 0 ]; then
    echo "$failures test(s) failed"
    exit 1
fi
echo "All tests passed"
