#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )); then
    printf 'Usage: %s <image-in-rootful-podman-storage> <amd64|arm64>\n' "${0##*/}" >&2
    exit 2
fi

image=$1
case "$2" in
    amd64)
        qemu='qemu-system-x86_64'
        firmware=/usr/share/OVMF/OVMF_CODE_4M.fd
        variables=/usr/share/OVMF/OVMF_VARS_4M.fd
        machine=q35
        emulated_cpu=max
        console=ttyS0
        packages=(qemu-system-x86 ovmf)
        ;;
    arm64)
        qemu='qemu-system-aarch64'
        firmware=/usr/share/AAVMF/AAVMF_CODE.fd
        variables=/usr/share/AAVMF/AAVMF_VARS.fd
        machine=virt
        emulated_cpu='max,pauth-impdef=on'
        console=ttyAMA0
        packages=(qemu-system-arm qemu-efi-aarch64)
        ;;
    *)
        printf 'Unsupported architecture: %s\n' "$2" >&2
        exit 2
        ;;
esac
if [[ -w /dev/kvm ]]; then
    qemu_args=(-accel kvm -cpu host)
else
    qemu_args=(-accel 'tcg,thread=multi' -cpu "$emulated_cpu")
fi
sudo apt-get update
sudo apt-get install -y --no-install-recommends btrfs-progs dosfstools fdisk "${packages[@]}"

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
trap 'detach_disk && rm -rf -- "$workdir"' EXIT

# Start a one-shot service in the booted OS using only the VM's kernel arguments.
mapfile -t rpm_packages < build_files/packages.txt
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
    if [[ "$2" == amd64 ]]; then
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

sudo podman run --rm --privileged --pid=host --ipc=host \
    --security-opt label=type:unconfined_t \
    -v /dev:/dev -v /var/lib/containers:/var/lib/containers \
    -v "$target:/target:rbind" --entrypoint bootc "$image" install to-filesystem \
    --generic-image --skip-fetch-check --boot-mount-spec "UUID=$boot_uuid" \
    --karg="root=UUID=$root_uuid" \
    --karg=ignition.platform.id=qemu \
    --karg='systemd.run="/usr/bin/bootc status --json"' \
    --karg="systemd.run=\"/usr/bin/rpm -q --whatprovides --$packages_to_check\"" \
    --karg='systemd.run="/usr/bin/echo ZIDENICE_BOOT_SMOKE_PASSED"' \
    --karg=systemd.run_success_action=poweroff --karg=systemd.run_failure_action=poweroff \
    --karg=systemd.default_device_timeout_sec=300s \
    --karg="console=$console,115200n8" /target
detach_disk

cp -- "$variables" "$workdir/vars.fd"
timeout --kill-after=15s 8m "$qemu" -machine "$machine" "${qemu_args[@]}" \
    -display none -monitor none -serial stdio -m 4096 -smp 4 \
    -nic none -no-reboot \
    -drive "if=pflash,format=raw,readonly=on,file=$firmware" \
    -drive "if=pflash,format=raw,file=$workdir/vars.fd" \
    -drive "if=virtio,format=raw,file=$disk" \
    | tee "$workdir/serial.log"
tr -d '\r' < "$workdir/serial.log" | grep -E '(^|echo\[[0-9]+\]: )ZIDENICE_BOOT_SMOKE_PASSED$'
