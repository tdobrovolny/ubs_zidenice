#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )); then
    printf 'Usage: %s <image-in-rootful-podman-storage> <amd64|arm64>\n' "${0##*/}" >&2
    exit 2
fi
image=$1
arch=$2

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
# shellcheck source=scripts/smoke-vm.sh
source "$script_dir/smoke-vm.sh"
workdir=$(mktemp -d)
target="$workdir/sysroot"
loop_device=
detach_disk() {
    if mountpoint -q "$target"; then
        sudo umount --recursive "$target" || return
    fi
    if [[ -n "$loop_device" ]]; then
        sudo losetup --detach "$loop_device" || return
        loop_device=
    fi
}
cleanup() {
    local status=$?
    smoke_vm_stop
    if (( status != 0 )); then
        smoke_vm_diagnostics
    fi
    detach_disk && rm -rf -- "$workdir"
}
trap cleanup EXIT
smoke_vm_prepare "$arch"
if [[ "${SMOKE_INSTALL_DEPS:-0}" == 1 ]]; then
    sudo apt-get update
    # shellcheck disable=SC2154 # Populated by smoke_vm_prepare.
    sudo apt-get install -y --no-install-recommends btrfs-progs dosfstools fdisk "${qemu_packages[@]}"
fi

mapfile -t rpm_packages < "$script_dir/../build_files/packages.txt"
printf -v packages_to_check ' %q' "${rpm_packages[@]}"

# CoreOS GRUB locates its configuration on a separate filesystem named boot.
disk="$workdir/disk.raw"
truncate -s 12G "$disk"
{
    cat <<'EOF'
label: gpt
size=512MiB, type=U
size=1GiB, type=L
size=10GiB, type=L
EOF
    if [[ "$arch" == amd64 ]]; then
        # bootupd installs both the BIOS and the UEFI components on amd64.
        echo 'size=2MiB, type=21686148-6449-6E6F-744E-656564454649'
    fi
} | sfdisk "$disk"
loop_device=$(sudo losetup --find --show --partscan "$disk")
sudo udevadm settle
sudo mkfs.vfat -n EFI-SYSTEM "${loop_device}p1"
sudo mkfs.ext4 -L boot "${loop_device}p2"
sudo mkfs.btrfs -L root "${loop_device}p3"
boot_uuid=$(sudo blkid -s UUID -o value "${loop_device}p2")
root_uuid=$(sudo blkid -s UUID -o value "${loop_device}p3")
mkdir -- "$target"
sudo mount "${loop_device}p3" "$target"
sudo mkdir "$target/boot"
sudo mount "${loop_device}p2" "$target/boot"
sudo mkdir "$target/boot/efi"
sudo mount "${loop_device}p1" "$target/boot/efi"

# shellcheck disable=SC2154 # console is populated by smoke_vm_prepare.
sudo podman run --rm --privileged --pid=host --ipc=host \
    --security-opt label=type:unconfined_t \
    -v /dev:/dev -v /var/lib/containers:/var/lib/containers \
    -v "$workdir/ssh.pub:/smoke.pub:ro" -v "$target:/target:rbind" \
    --entrypoint bootc "$image" install to-filesystem \
    --root-ssh-authorized-keys /smoke.pub \
    --generic-image --skip-fetch-check --boot-mount-spec "UUID=$boot_uuid" \
    --karg="root=UUID=$root_uuid" \
    --karg=ignition.platform.id=qemu \
    --karg=systemd.default_device_timeout_sec=300s \
    --karg="console=$console,115200n8" /target
detach_disk

smoke_vm_start "$disk" raw root
smoke_wait_boot
if [[ ${SMOKE_CHECK_SYSUSERS_ORDER:-0} == 1 ]]; then
    smoke_ssh bash -s <<'EOF'
set -eu
export LC_ALL=C
nsresourced=systemd-nsresourced.service
sysusers=systemd-sysusers.service
systemctl show -p Id -p Result -p TimeoutStartUSec -p Wants -p After \
    -p ActiveEnterTimestampMonotonic -p InactiveExitTimestampMonotonic "$nsresourced" "$sysusers"
systemctl is-active "$nsresourced"
systemctl is-active "$sysusers"
test "$(systemctl show -p TimeoutStartUSec --value "$nsresourced")" = 3min
ns_ready=$(systemctl show -p ActiveEnterTimestampMonotonic --value "$nsresourced")
sysusers_start=$(systemctl show -p InactiveExitTimestampMonotonic --value "$sysusers")
test "$ns_ready" -gt 0
test "$sysusers_start" -ge "$ns_ready"
EOF
fi
smoke_ssh bootc status --json | jq -e '.status.booted.image.imageDigest | startswith("sha256:")'
smoke_ssh "rpm -q --whatprovides --$packages_to_check"
smoke_ssh "/usr/bin/python3 -c 'import cryptography, firewall, requests, selinux'"
smoke_ssh semanage --help
smoke_ssh consul version
smoke_ssh runuser -u consul -- test -w /opt/consul
smoke_ssh prometheus-node-exporter --version
smoke_ssh filebeat version
for unit in consul.service prometheus-node-exporter.service filebeat.service; do
    enabled=$(smoke_ssh systemctl is-enabled "$unit" || :)
    active=$(smoke_ssh systemctl is-active "$unit" || :)
    printf '%s: %s, %s\n' "$unit" "$enabled" "$active"
    [[ "$enabled" == disabled && "$active" == inactive ]]
done
smoke_updates
smoke_guest docker runtime
smoke_guest podman runtime
smoke_guest docker firewall-init
smoke_guest_agent
echo 'Zidenice boot smoke test passed'
