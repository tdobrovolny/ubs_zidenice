#!/usr/bin/env bash
set -euo pipefail

if (( $# != 4 )) || [[ $2 != qcow2 && $2 != raw ]]; then
    printf 'Usage: %s <disk-image> <qcow2|raw> <amd64|arm64> <bootc-image-reference>\n' "${0##*/}" >&2
    exit 2
fi
disk=$(realpath -- "$1")
format=$2
arch=$3
expected_image=$4
expected_fs=${ROOT_FS:-xfs}

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
# shellcheck source=scripts/smoke-vm.sh
source "$script_dir/smoke-vm.sh"
workdir=$(mktemp -d)
cleanup() {
    local status=$?
    smoke_vm_stop
    if (( status != 0 )); then
        smoke_vm_diagnostics
    fi
    rm -rf -- "$workdir"
}
trap cleanup EXIT
smoke_vm_prepare "$arch"

jq -n --arg key "$(cat "$workdir/ssh.pub")" '{
    ignition: {version: "3.2.0"},
    passwd: {users: [{name: "core", sshAuthorizedKeys: [$key]}]},
    storage: {files: [{
        path: "/etc/zidenice-ignition-smoke",
        overwrite: true,
        contents: {source: "data:,provisioned"}
    }]},
    systemd: {units: [{name: "zincati.service", mask: true}]}
}' > "$workdir/config.ign"

if [[ $format == qcow2 ]]; then
    qemu-img check -f qcow2 "$disk"
fi
# Keep the release artifact pristine, including its first-boot stamp.
qemu-img create -q -f qcow2 -F "$format" -b "$disk" "$workdir/guest.qcow2"
smoke_vm_start "$workdir/guest.qcow2" qcow2 core \
    -fw_cfg "name=opt/com.coreos/config,file=$workdir/config.ign"
smoke_wait_boot
assert_booted_image() {
    smoke_ssh sudo bootc status --json | jq -e --arg image "$expected_image" '
        .status.booted.image |
        .image.image == $image and (.imageDigest | startswith("sha256:"))
    '
}

assert_booted_image
[[ $(smoke_ssh findmnt -n -o FSTYPE --mountpoint /sysroot) == "$expected_fs" ]]
if [[ $expected_fs == btrfs ]]; then
    [[ $(smoke_ssh findmnt -n -o FSROOT --mountpoint /sysroot) == /root ]]
fi
# shellcheck disable=SC2016 # Resolve the root device in the guest.
root_bytes=$(smoke_ssh 'sudo blockdev --getsize64 "$(findmnt -nv -o SOURCE --mountpoint /sysroot)"')
printf 'Root partition size: %s bytes\n' "$root_bytes"
test "$root_bytes" -ge $((10 * 1024 ** 3))
[[ $(smoke_ssh cat /etc/zidenice-ignition-smoke) == provisioned ]]
smoke_ssh 'grep -Fqw ignition.firstboot /proc/cmdline && mountpoint -q /boot && test ! -e /boot/ignition.firstboot'
smoke_ssh 'printf rebooted | sudo tee /etc/zidenice-ignition-smoke >/dev/null'
smoke_reboot

assert_booted_image
smoke_ssh '! grep -Fqw ignition.firstboot /proc/cmdline'
[[ $(smoke_ssh cat /etc/zidenice-ignition-smoke) == rebooted ]]
echo 'Zidenice booted directly and applied Ignition once'
