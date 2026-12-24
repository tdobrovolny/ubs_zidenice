#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154
# Shared QEMU and SSH helpers. Sourced by the two VM smoke tests.

smoke_vm_prepare() {
    case "$1" in
        amd64)
            qemu='qemu-system-x86_64'
            machine=q35
            emulated_cpu=max
            console=ttyS0
            firmware=/usr/share/OVMF/OVMF_CODE_4M.fd
            variables=/usr/share/OVMF/OVMF_VARS_4M.fd
            qemu_packages=(qemu-system-x86 ovmf)
            ;;
        arm64)
            qemu='qemu-system-aarch64'
            machine=virt
            emulated_cpu='max,pauth-impdef=on'
            console=ttyAMA0
            firmware=/usr/share/AAVMF/AAVMF_CODE.fd
            variables=/usr/share/AAVMF/AAVMF_VARS.fd
            qemu_packages=(qemu-system-arm qemu-efi-aarch64)
            ;;
        *) printf 'Unsupported architecture: %s\n' "$1" >&2; exit 2 ;;
    esac
    acceleration=(-accel 'tcg,thread=multi' -cpu "$emulated_cpu")
    if [[ -w /dev/kvm && ("$1:$(uname -m)" == amd64:x86_64 || "$1:$(uname -m)" == arm64:aarch64) ]]; then
        acceleration=(-accel kvm -cpu host)
    fi
    vm_pid=
    ssh-keygen -q -t ed25519 -N '' -f "$workdir/ssh"
}

smoke_vm_start() {
    local disk=$1 format=$2 user=$3
    shift 3
    if [[ "$qemu" == qemu-system-x86_64 && ! -e "$firmware" ]]; then
        firmware=/usr/share/OVMF/OVMF_CODE.fd
        variables=/usr/share/OVMF/OVMF_VARS.fd
    fi
    firmware=${SMOKE_QEMU_FIRMWARE:-$firmware}
    variables=${SMOKE_QEMU_VARS:-$variables}
    cp -- "$variables" "$workdir/vars.fd"
    # QEMU does not accept port zero in a forwarding rule.
    local port
    port=$(python3 - <<'PY'
import socket
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    print(sock.getsockname()[1])
PY
)
    ssh_args=(-i "$workdir/ssh" -p "$port" -o BatchMode=yes -o IdentitiesOnly=yes
        -o ConnectTimeout=3 -o ServerAliveInterval=5 -o ServerAliveCountMax=3
        -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$workdir/known_hosts"
        -o LogLevel=ERROR "$user@127.0.0.1")
    # The guest boots from disk. Leave the optional network boot ROM disabled.
    printf 'QEMU: %s on %s, acceleration=%s, cpu=%s\n' \
        "$qemu" "$(uname -m)" "${acceleration[1]}" "${acceleration[3]}"
    "$qemu" --version
    "$qemu" -machine "$machine" "${acceleration[@]}" \
        -display none -monitor none -serial "file:$workdir/serial.log" -m 4096 -smp 4 \
        -netdev "user,id=smoke-net,hostfwd=tcp:127.0.0.1:$port-:22" \
        -device virtio-net-pci,netdev=smoke-net,romfile= \
        -device virtio-serial-pci \
        -chardev "socket,id=qga,path=$workdir/qga.sock,server=on,wait=off" \
        -device virtserialport,chardev=qga,name=org.qemu.guest_agent.0 \
        -drive "if=pflash,format=raw,readonly=on,file=$firmware" \
        -drive "if=pflash,format=raw,file=$workdir/vars.fd" \
        -drive "if=virtio,format=$format,file=$disk" "$@" &
    vm_pid=$!
}

smoke_ssh() {
    timeout --kill-after=5s "${SMOKE_COMMAND_TIMEOUT:-15m}" ssh "${ssh_args[@]}" "$@"
}

smoke_boot_sample() {
    local elapsed=$1 cpu_ticks host_user host_nice host_system host_idle host_iowait host_irq host_softirq host_steal
    local pressure=unavailable
    cpu_ticks=$(awk '{ sub(/^.*\) /, ""); print $12 + $13 }' "/proc/$vm_pid/stat" 2>/dev/null) || return 0
    read -r _ host_user host_nice host_system host_idle host_iowait host_irq host_softirq host_steal _ < /proc/stat
    if [[ -r /proc/pressure/cpu ]]; then
        pressure=$(awk '/^some / {print $5; exit}' /proc/pressure/cpu)
        pressure=${pressure#total=}
    fi
    printf '%s,%s,%s,%s,%s\n' "$elapsed" "$cpu_ticks" \
        "$((host_user + host_nice + host_system + host_idle + host_iowait + host_irq + host_softirq + host_steal))" \
        "$host_steal" "$pressure" >> "$SMOKE_BOOT_METRICS"
}

smoke_wait_boot() {
    local previous=${1:-} current timeout=${SMOKE_BOOT_TIMEOUT:-480}
    local start=$SECONDS next_sample=0 elapsed
    local deadline=$((start + timeout))
    if [[ -n ${SMOKE_BOOT_METRICS:-} ]]; then
        printf '# clock_ticks_per_second=%s\nelapsed_seconds,qemu_cpu_ticks,host_cpu_ticks,host_steal_ticks,host_cpu_pressure_some_usec\n' \
            "$(getconf CLK_TCK)" >> "$SMOKE_BOOT_METRICS"
    fi
    while kill -0 "$vm_pid" 2>/dev/null && (( SECONDS < deadline )); do
        elapsed=$((SECONDS - start))
        if [[ -n ${SMOKE_BOOT_METRICS:-} ]] && (( elapsed >= next_sample )); then
            smoke_boot_sample "$elapsed"
            next_sample=$((elapsed + 10))
        fi
        if current=$(timeout 8s ssh "${ssh_args[@]}" cat /proc/sys/kernel/random/boot_id 2>/dev/null) &&
            [[ -n "$current" && "$current" != "$previous" ]]; then
            if [[ -n ${SMOKE_BOOT_METRICS:-} ]]; then
                smoke_boot_sample "$((SECONDS - start))"
            fi
            boot_id=$current
            printf 'VM booted with ID %s after %ss\n' "$boot_id" "$((SECONDS - start))"
            return
        fi
        sleep 2
    done
    if [[ -n ${SMOKE_BOOT_METRICS:-} ]]; then
        smoke_boot_sample "$((SECONDS - start))"
    fi
    if kill -0 "$vm_pid" 2>/dev/null; then
        printf 'SSH boot check timed out after %ss (limit %ss). QEMU is still running.\n' \
            "$((SECONDS - start))" "$timeout" >&2
    else
        printf 'QEMU exited after %ss before SSH confirmed a new boot.\n' "$((SECONDS - start))" >&2
    fi
    return 1
}

smoke_reboot() {
    # Schedule the reboot after SSH has had a chance to report success.
    smoke_ssh sudo systemd-run --on-active=2s systemctl reboot
    smoke_wait_boot "$boot_id"
}

smoke_guest() {
    smoke_ssh sudo bash -s -- "$@" < "$script_dir/smoke-runtime.sh"
}

smoke_updates() {
    local login
    smoke_ssh sudo bash -s < "$script_dir/smoke-updates.sh"
    # A command session skips PAM's login banner. Request a real login shell.
    login=$(timeout 60s ssh -S none -tt "${ssh_args[@]}" <<< 'exit')
    grep -F 'Zidenice update staged.' <<< "$login"
    smoke_ssh sudo bash -s -- cleanup < "$script_dir/smoke-updates.sh"
}

smoke_guest_agent() {
    smoke_ssh sudo systemctl start qemu-guest-agent.service
    python3 - "$workdir/qga.sock" <<'PY'
import json
import socket
import sys

with socket.socket(socket.AF_UNIX) as sock:
    sock.settimeout(15)
    sock.connect(sys.argv[1])
    sock.sendall(b'{"execute":"guest-ping","id":"zidenice-smoke"}\n')
    with sock.makefile("rb") as stream:
        for line in stream:
            reply = json.loads(line)
            if reply.get("id") == "zidenice-smoke":
                if reply.get("return") != {}:
                    sys.exit(f"QEMU guest-agent ping failed: {reply}")
                print("QEMU guest-agent ping passed")
                break
        else:
            sys.exit("QEMU guest-agent socket closed without replying")
PY
}

smoke_vm_stop() {
    if [[ -n "${vm_pid:-}" ]]; then
        kill "$vm_pid" 2>/dev/null || true
        wait "$vm_pid" 2>/dev/null || true
    fi
}

smoke_vm_diagnostics() {
    if [[ -s "$workdir/serial.log" ]]; then
        if [[ -n "${SMOKE_SERIAL_LOG:-}" ]]; then
            cp -- "$workdir/serial.log" "$SMOKE_SERIAL_LOG" ||
                printf 'Could not save serial console to %s\n' "$SMOKE_SERIAL_LOG" >&2
        fi
        if (( ${1:-1} != 0 )); then
            tail -n 150 "$workdir/serial.log" >&2
        fi
    fi
}
