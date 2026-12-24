#!/usr/bin/env bash
set -euo pipefail

if (( $# < 4 || $# > 5 )); then
    cat >&2 <<USAGE
Usage: ${0##*/} <FCOS-qemu.qcow2> <amd64|arm64> <docker|podman> <local-candidate> [local-previous]
Without a previous image, rebase Fedora CoreOS directly to the candidate.
With a previous image, rebase to it, upgrade via the same tag, then roll back.
USAGE
    exit 2
fi
fcos=$(realpath -- "$1")
arch=$2
engine=$3
candidate=$4
previous=${5:-}
test -f "$fcos"
case "$engine" in
    docker|podman) ;;
    *) echo "Unsupported container engine: $engine" >&2; exit 2 ;;
esac
podman image exists "$candidate"
if [[ -n "$previous" ]]; then
    podman image exists "$previous"
fi

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
# shellcheck source=scripts/smoke-vm.sh
source "$script_dir/smoke-vm.sh"
workdir=$(mktemp -d)
registry=
cleanup() {
    local status=$?
    smoke_vm_stop
    if [[ -n "$registry" ]]; then
        podman rm -fv "$registry" >/dev/null || true
    fi
    if (( status != 0 )); then
        smoke_vm_diagnostics
    fi
    rm -rf -- "$workdir"
}
trap cleanup EXIT
smoke_vm_prepare "$arch"

# Serve only on loopback. QEMU user networking exposes it as 10.0.2.2
# to this disposable guest. The guest trusts HTTP only for this registry.
registry=$(podman run --quiet -d --publish 127.0.0.1::5000 docker.io/library/registry:2)
host_registry=$(podman port "$registry" 5000/tcp)
guest_registry=10.0.2.2:${host_registry##*:}
repository=zidenice/smoke
ref="$guest_registry/$repository:current"

publish_image() {
    podman push --quiet --tls-verify=false --digestfile "$workdir/digest" \
        "$1" "docker://$host_registry/$repository:current"
    cat "$workdir/digest"
}

ignition_config=$(printf '[[registry]]\nlocation = "%s"\ninsecure = true\n' "$guest_registry" | base64 -w0)
jq -n --arg key "$(cat "$workdir/ssh.pub")" --arg registries "data:;base64,$ignition_config" '
    {
        ignition: {version: "3.2.0"},
        passwd: {users: [{name: "core", sshAuthorizedKeys: [$key]}]},
        storage: {files: [{
            path: "/etc/containers/registries.conf.d/99-zidenice-smoke.conf",
            mode: 420,
            contents: {source: $registries}
        }]},
        systemd: {units: [{name: "zincati.service", mask: true}]}
    }
' > "$workdir/config.ign"

# An overlay keeps the Fedora CoreOS download reusable and untouched.
qemu-img create -q -f qcow2 -F qcow2 -b "$fcos" "$workdir/fcos.qcow2" 32G
smoke_vm_start "$workdir/fcos.qcow2" qcow2 core \
    -fw_cfg "name=opt/com.coreos/config,file=$workdir/config.ign"
smoke_wait_boot
smoke_ssh rpm-ostree status --json | jq -e '
    any(.deployments[]; .booted and .osname == "fedora-coreos")
' >/dev/null

assert_deployment() {
    local slot=$1 expected=$2
    smoke_ssh rpm-ostree status --json | jq -e --arg slot "$slot" --arg digest "$expected" '
        (if $slot == "booted" then .deployments[] | select(.booted) else .deployments[0] | select(.staged) end) |
        .["container-image-reference-digest"] == $digest
    ' >/dev/null
}

if [[ -z "$previous" ]]; then
    candidate_digest=$(publish_image "$candidate")
    printf 'Rebasing Fedora CoreOS directly to %s\n' "$candidate_digest"
    smoke_ssh sudo rpm-ostree rebase "ostree-unverified-registry:$guest_registry/$repository@$candidate_digest"
    assert_deployment staged "$candidate_digest"
    smoke_reboot
    assert_deployment booted "$candidate_digest"
    smoke_updates
    smoke_guest "$engine" runtime
    smoke_guest "$engine" firewall-init
    smoke_guest_agent
else
    previous_digest=$(publish_image "$previous")
    printf 'Rebasing Fedora CoreOS to previous release %s\n' "$previous_digest"
    smoke_ssh sudo rpm-ostree rebase "ostree-unverified-registry:$ref"
    assert_deployment staged "$previous_digest"
    smoke_reboot
    assert_deployment booted "$previous_digest"
    smoke_guest "$engine" runtime
    smoke_guest "$engine" volume-create
    smoke_guest "$engine" firewall-init

    candidate_digest=$(publish_image "$candidate")
    test "$candidate_digest" != "$previous_digest"
    printf 'Upgrading to %s via %s\n' "$candidate_digest" "$ref"
    smoke_ssh sudo rpm-ostree upgrade
    assert_deployment staged "$candidate_digest"
    smoke_reboot
    assert_deployment booted "$candidate_digest"
    smoke_updates
    smoke_guest "$engine" runtime
    smoke_guest "$engine" volume-check
    smoke_guest "$engine" firewall-check
    smoke_guest_agent

    printf 'Rolling back to %s\n' "$previous_digest"
    smoke_ssh sudo rpm-ostree rollback
    smoke_reboot
    assert_deployment booted "$previous_digest"
    smoke_guest "$engine" runtime
    smoke_guest "$engine" volume-check
    smoke_guest "$engine" firewall-check
    smoke_guest_agent
fi
echo 'Zidenice lifecycle smoke test passed'
