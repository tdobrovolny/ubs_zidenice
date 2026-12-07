#!/bin/bash

set -ouex pipefail

### Install packages

# Packages can be installed from any enabled yum repo on the image.
# RPMfusion repos are available by default in ublue main images
# List of rpmfusion packages can be found here:
# https://mirrors.rpmfusion.org/mirrorlist?path=free/fedora/updates/43/x86_64/repoview/index.html&protocol=https&redirect=1

# Record the RPMs added or upgraded by this layer, including dependencies.
rpm_inventory() {
    rpm -qa --queryformat '%{NAME}.%{ARCH}\t%{EPOCHNUM}:%{VERSION}-%{RELEASE}\n' | LC_ALL=C sort -u
}

inventory_dir=$(mktemp -d)
trap 'rm -rf -- "$inventory_dir"' EXIT

mapfile -t rpm_packages < "$(dirname -- "${BASH_SOURCE[0]}")/packages.txt"
rpm_inventory > "$inventory_dir/base"
dnf5 install -y "${rpm_packages[@]}"
rpm_inventory > "$inventory_dir/installed"
# DNF can satisfy a requested name with another package, as with iotop-c.
rpm -q --whatprovides --queryformat '%{NAME}.%{ARCH}\n' -- "${rpm_packages[@]}" > "$inventory_dir/requested"

mkdir -p /usr/share/zidenice
{
    cat "$inventory_dir/requested"
    LC_ALL=C comm -13 "$inventory_dir/base" "$inventory_dir/installed" |
        awk '!/^gpg-pubkey\./ { print $1 }'
} | LC_ALL=C sort -u > /usr/share/zidenice/layered-rpms.txt

# Use a COPR Example:
#
# dnf5 -y copr enable ublue-os/staging
# dnf5 -y install package
# Disable COPRs so they don't end up enabled on the final image:
# dnf5 -y copr disable ublue-os/staging

#### Example for enabling a System Unit File

# systemctl enable podman.socket
