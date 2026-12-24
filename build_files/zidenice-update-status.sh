#!/usr/bin/bash
set -euo pipefail

# Read the same marker as the path unit. rpm-ostreed can still report
# the previous deployment while it finishes a staging or cleanup transaction.
motd=/run/motd.d/90-zidenice-update
mkdir -p /run/motd.d
if [[ -e /run/ostree/staged-deployment ]]; then
    pending=1
    echo 'Zidenice update staged. Reboot manually when ready. Details: rpm-ostree status' > "$motd"
else
    pending=0
    rm -f "$motd"
fi

# Node Exporter only reads *.prom. Publish a complete sample in one rename.
tmp=$(mktemp "/run/.zidenice-update.XXXXXX")
trap 'rm -f "$tmp"' EXIT
cat > "$tmp" <<METRIC
# HELP zidenice_update_staged Whether an OSTree deployment is staged for the next reboot.
# TYPE zidenice_update_staged gauge
zidenice_update_staged $pending
METRIC
chmod 0644 "$tmp"
mv -fT "$tmp" "/run/zidenice-update.prom"
