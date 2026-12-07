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
        console=ttyS0
        packages=(qemu-system-x86 ovmf)
        ;;
    arm64)
        qemu='qemu-system-aarch64'
        firmware=/usr/share/AAVMF/AAVMF_CODE.fd
        variables=/usr/share/AAVMF/AAVMF_VARS.fd
        machine=virt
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
    qemu_args=(-accel tcg -cpu max)
fi
sudo apt-get update
sudo apt-get install -y --no-install-recommends "${packages[@]}"

workdir=$(mktemp -d)
trap 'rm -rf -- "$workdir"' EXIT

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

truncate -s 12G "$workdir/disk.raw"
sudo podman run --rm --privileged --pid=host --ipc=host \
    --security-opt label=type:unconfined_t \
    -v /dev:/dev -v /var/lib/containers:/var/lib/containers \
    -v "$workdir:/output" --entrypoint bootc "$image" install to-disk \
    --filesystem btrfs --generic-image --skip-fetch-check --via-loopback \
    --karg=ignition.firstboot --karg=ignition.platform.id=qemu \
    --karg="console=$console,115200n8" /output/disk.raw

cp -- "$variables" "$workdir/vars.fd"
timeout --kill-after=15s 12m "$qemu" -machine "$machine" "${qemu_args[@]}" \
    -display none -monitor none -serial stdio -m 4096 -smp 2 \
    -nic none -no-reboot \
    -drive "if=pflash,format=raw,readonly=on,file=$firmware" \
    -drive "if=pflash,format=raw,file=$workdir/vars.fd" \
    -drive "if=virtio,format=raw,file=$workdir/disk.raw" \
    -fw_cfg "name=opt/com.coreos/config,file=$workdir/smoke.ign" \
    | tee "$workdir/serial.log"
tr -d '\r' < "$workdir/serial.log" | grep -Fx ZIDENICE_BOOT_SMOKE_PASSED
