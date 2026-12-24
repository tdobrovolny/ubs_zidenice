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
    if (( status != 0 )) || [[ -n ${SMOKE_SERIAL_LOG:-} ]]; then
        smoke_vm_diagnostics "$status"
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
if [[ ${SMOKE_BOOT_ONLY:-0} == 1 && ${SMOKE_BOOT_PROFILE:-default} != default ]]; then
    sudo bash -euo pipefail -s -- "$target" "$SMOKE_BOOT_PROFILE" <<'EOF'
target=$1
profile=$2
shopt -s nullglob
deployments=("$target"/ostree/deploy/*/deploy/*.0/etc)
if (( ${#deployments[@]} != 1 )); then
    echo 'Expected one deployment on the fresh diagnostic disk.' >&2
    exit 1
fi
unit_dir="${deployments[0]}/systemd/system"
case "$profile" in
    both-180) sysusers_override=$'[Service]\nTimeoutStartSec=180s' ;;
    ordered-180) sysusers_override=$'[Unit]\nWants=systemd-nsresourced.service\nAfter=systemd-nsresourced.service' ;;
    *) printf 'Unknown diagnostic boot profile: %s\n' "$profile" >&2; exit 2 ;;
esac
# bootc finalizes the installation by remounting the filesystems read-only.
mount -o remount,rw "$target"
mkdir -p "$unit_dir"/{systemd-nsresourced,systemd-sysusers}.service.d
printf '[Service]\nTimeoutStartSec=180s\n' > "$unit_dir/systemd-nsresourced.service.d/90-smoke-boot.conf"
printf '%s\n' "$sysusers_override" > "$unit_dir/systemd-sysusers.service.d/90-smoke-boot.conf"
mount -o remount,ro "$target"
EOF
fi
detach_disk

smoke_vm_start "$disk" raw root
smoke_wait_boot
if [[ ${SMOKE_BOOT_ONLY:-0} == 1 ]]; then
    smoke_ssh bootc status --json | jq -e --arg image "$image" --arg arch "$arch" '
        .status.booted.image.image.image == $image and
        .status.booted.image.architecture == $arch
    '
    smoke_ssh systemctl show -p Id -p Wants -p After -p Before -p Result -p ActiveState \
        -p TimeoutStartUSec -p InactiveExitTimestampMonotonic -p ActiveEnterTimestampMonotonic \
        systemd-nsresourced.service systemd-sysusers.service
    smoke_ssh journalctl -b -u systemd-nsresourced.service -u systemd-sysusers.service --no-pager -o short-monotonic
    for unit in systemd-nsresourced.service systemd-sysusers.service; do
        smoke_ssh systemctl is-active "$unit"
    done
    exit 0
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
