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

build_dir=$(dirname -- "${BASH_SOURCE[0]}")
install -Dm 0644 "$build_dir/btrfs-disk.yaml" /usr/lib/image-builder/bootc/variant.d/btrfs/disk.yaml
mapfile -t rpm_packages < "$build_dir/packages.txt"
install -m 0644 "$build_dir/management-agents.repo" /etc/yum.repos.d/zidenice-management-agents.repo
install -m 0644 "$build_dir/05-zidenice-management-agents.preset" /usr/lib/systemd/system-preset/
# Let the Consul RPM follow the /opt symlink during installation.
mkdir -p /var/opt
rpm_inventory > "$inventory_dir/base"
dnf5 install -y "${rpm_packages[@]}"
systemctl --root=/ preset consul.service prometheus-node-exporter.service filebeat.service
# The Consul RPM creates /opt/consul during installation. On bootc, /opt
# points into persistent /var, so provision the account and directory at boot.
install -m 0644 "$build_dir/consul.sysusers.conf" /usr/lib/sysusers.d/zidenice-consul.conf
install -m 0644 "$build_dir/consul.tmpfiles.conf" /usr/lib/tmpfiles.d/zidenice-consul.conf
units=/usr/lib/systemd/system
# Let namespace BPF setup finish before sysusers queries its user database.
install -Dm 0644 "$build_dir/systemd-nsresourced-boot.conf" "$units/systemd-nsresourced.service.d/50-zidenice-boot.conf"
install -Dm 0644 "$build_dir/systemd-sysusers-boot.conf" "$units/systemd-sysusers.service.d/50-zidenice-boot.conf"
# Refresh once at boot and on staging or cancellation, including on upgraded hosts.
install -m 0644 "$build_dir/zidenice-update-status.tmpfiles.conf" /usr/lib/tmpfiles.d/zidenice-update-status.conf
install -m 0755 "$build_dir/zidenice-update-status.sh" /usr/libexec/zidenice-update-status
for suffix in service path; do
    unit=zidenice-update-status.$suffix
    install -m 0644 "$build_dir/$unit" "$units/"
    ln -s "../$unit" "$units/multi-user.target.wants/$unit"
done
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
