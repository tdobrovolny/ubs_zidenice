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
    qemu_args=(-accel tcg,thread=multi -cpu "$emulated_cpu")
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

# Ignition installs a one-shot check into the disposable guest.
package_list=$(base64 -w 0 build_files/packages.txt)
script=$(cat <<'EOF'
#!/usr/bin/bash
set -euo pipefail
bootc status --json
mapfile -t rpm_packages < /etc/zidenice-smoke-rpms
rpm -q --whatprovides -- "${rpm_packages[@]}"
echo ZIDENICE_BOOT_SMOKE_PASSED
systemctl --no-block poweroff
EOF
)
unit=$(cat <<EOF
[Unit]
Description=Check the booted Zidenice image
FailureAction=poweroff

[Service]
Type=oneshot
ExecStart=/usr/bin/bash /etc/zidenice-smoke.sh
StandardOutput=tty
StandardError=tty
TTYPath=/dev/$console

[Install]
WantedBy=multi-user.target
EOF
)
jq -n --arg script "$(printf '%s\n' "$script" | base64 -w 0)" --arg packages "$package_list" --arg unit "$unit" '
  def file($path; $data): {path: $path, mode: 420, contents: {source: ("data:;base64," + $data)}};
  {
    ignition: {version: "3.4.0"},
    storage: {files: [file("/etc/zidenice-smoke.sh"; $script), file("/etc/zidenice-smoke-rpms"; $packages)]},
    systemd: {units: [{name: "zidenice-smoke.service", enabled: true, contents: $unit}]}
  }
' > "$workdir/smoke.ign"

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
    --karg=ignition.firstboot --karg=ignition.platform.id=qemu \
    --karg=systemd.default_device_timeout_sec=300s \
    --karg="console=$console,115200n8" /target
detach_disk

cp -- "$variables" "$workdir/vars.fd"
timeout --kill-after=15s 8m "$qemu" -machine "$machine" "${qemu_args[@]}" \
    -display none -monitor none -serial stdio -m 4096 -smp 4 \
    -nic user,restrict=on,model=virtio-net-pci -no-reboot \
    -drive "if=pflash,format=raw,readonly=on,file=$firmware" \
    -drive "if=pflash,format=raw,file=$workdir/vars.fd" \
    -drive "if=virtio,format=raw,file=$disk" \
    -fw_cfg "name=opt/com.coreos/config,file=$workdir/smoke.ign" \
    | tee "$workdir/serial.log"
tr -d '\r' < "$workdir/serial.log" | grep -Fx ZIDENICE_BOOT_SMOKE_PASSED
