#!/usr/bin/env bash
# Runs as root inside a disposable Zidenice VM.
set -euo pipefail

engine=${1:?Expected docker or podman}
action=${2:-runtime}
case "$engine" in
    docker|podman) ;;
    *) echo "Unsupported container engine: $engine" >&2; exit 2 ;;
esac
export PODMAN_COMPOSE_PROVIDER=/usr/bin/podman-compose
image=docker.io/library/alpine:latest
message='Zidenice smoke test OK'
volume=zidenice-smoke-data

check_output() {
    local output
    output=$("$@") || return
    printf '%s\n' "$output"
    test "$output" = "$message"
}

start_engine() {
    if [[ "$engine" == docker ]]; then
        systemctl start docker.service
    fi
}

runtime() (
    test "$(getenforce)" = Enforcing
    start_engine
    "$engine" version
    "$engine" compose version
    "$engine" info
    check_output "$engine" run --rm "$image" echo "$message"
    "$engine" run --rm "$image" cat /proc/self/attr/current |
        tr -d '\000' | grep -F ':container_t:'

    local project
    project=$(mktemp -d)
    trap 'rm -rf -- "$project"' EXIT
    cat > "$project/compose.yaml" <<YAML
services:
  smoke-test:
    image: $image
    command: ["echo", "$message"]
YAML
    local -a compose=("$engine" compose -p zidenice-smoke -f "$project/compose.yaml")
    local result=0
    {
        "${compose[@]}" up --exit-code-from smoke-test &&
            "${compose[@]}" logs smoke-test | grep -F "$message"
    } || result=$?
    "${compose[@]}" down
    return "$result"
)

firewall() (
    local namespace=zidenice-smoke address=192.0.2.1 peer=192.0.2.2 port=18080
    local url="http://$address:$port"
    systemctl start firewalld.service
    if [[ "$action" == firewall-init ]]; then
        firewall-cmd --permanent --new-zone="$namespace"
        firewall-cmd --permanent --zone="$namespace" --set-target=DROP
        firewall-cmd --permanent --zone="$namespace" --add-source="$peer/32"
    else
        firewall-cmd --permanent --zone="$namespace" --query-port="$port/tcp"
    fi
    firewall-cmd --reload

    local content server=
    content=$(mktemp -d)
    trap '
        if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; fi
        ip link del zsmoke-host 2>/dev/null || true
        ip netns del "$namespace" 2>/dev/null || true
        rm -rf -- "$content"
    ' EXIT
    printf '%s\n' "$message" > "$content/index.html"
    ip netns add "$namespace"
    ip link add zsmoke-host type veth peer name zsmoke-peer
    ip link set zsmoke-peer netns "$namespace"
    ip addr add "$address/30" dev zsmoke-host
    ip link set zsmoke-host up
    ip -n "$namespace" addr add "$peer/30" dev zsmoke-peer
    ip -n "$namespace" link set zsmoke-peer up
    python3 -m http.server "$port" --bind "$address" --directory "$content" &
    server=$!
    check_output curl -fsS --noproxy '*' --retry 5 --retry-connrefused --max-time 2 "$url"

    local -a probe=(ip netns exec "$namespace" curl -fsS --noproxy '*' --max-time 3 "$url")
    if [[ "$action" == firewall-init ]]; then
        local result=0
        "${probe[@]}" >/dev/null 2>&1 || result=$?
        if (( result != 28 )); then
            printf 'Expected firewalld to drop the probe (curl exit 28), got %s\n' "$result" >&2
            return 1
        fi
        echo 'Firewalld blocked the probe before opening the port'
        firewall-cmd --permanent --zone="$namespace" --add-port="$port/tcp"
        firewall-cmd --reload
    fi
    check_output "${probe[@]}"
)

case "$action" in
    runtime) runtime ;;
    firewall-init|firewall-check) firewall ;;
    volume-create)
        start_engine
        "$engine" volume create "$volume"
        "$engine" run --rm -v "$volume:/data" "$image" sh -ec 'echo "$1" > /data/smoke' sh "$message"
        ;;
    volume-check)
        start_engine
        "$engine" volume inspect "$volume" >/dev/null
        check_output "$engine" run --rm -v "$volume:/data:ro" "$image" cat /data/smoke
        ;;
    *) echo "Unsupported test: $action" >&2; exit 2 ;;
esac
