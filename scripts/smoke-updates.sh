#!/usr/bin/env bash
# Only run inside the disposable smoke VM.
set -euo pipefail

motd=/run/motd.d/90-zidenice-update
metric=/var/lib/prometheus/node-exporter/zidenice-update.prom
check_status() {
    local expected=$1
    for ((i=0; i<60; i++)); do
        if grep -qsx "zidenice_update_staged $expected" "$metric"; then
            if [[ $expected == 1 ]]; then
                grep -F 'Reboot manually' "$motd"
            else
                test ! -e "$motd"
            fi
            return
        fi
        sleep 1
    done
    journalctl -b -u zidenice-update-status.service --no-pager
    return 1
}

if [[ ${1:-} == cleanup ]]; then
    rpm-ostree cleanup --pending
    check_status 0
    exit
fi

LC_ALL=C rpm-ostree status | grep "^AutomaticUpdates: stage;"
systemctl is-enabled rpm-ostreed-automatic.timer
systemctl is-active rpm-ostreed-automatic.timer
systemctl is-active zidenice-update-status.path
for unit in zincati.service bootc-fetch-apply-updates.timer systemd-sysupdate-reboot.timer; do
    state=$(systemctl is-enabled "$unit" || :)
    [[ $state == disabled || $state == masked || $state == not-found ]]
    if systemctl is-active --quiet "$unit"; then exit 1; fi
done

check_status 0
# Stage a local change without needing a second image or contacting a registry.
rpm-ostree kargs --append=zidenice.smoke=1
check_status 1

# Exercise the packaged textfile collector without exposing a network service.
runuser -u prometheus -- prometheus-node-exporter --collector.disable-defaults \
    --collector.textfile --web.listen-address=127.0.0.1:19100 &
exporter=$!
trap 'kill "$exporter" 2>/dev/null || true' EXIT
curl --fail --silent --show-error --retry 10 --retry-connrefused --retry-delay 1 \
    http://127.0.0.1:19100/metrics | grep -x 'zidenice_update_staged 1'
