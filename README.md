# Zidenice

Zidenice is a custom bootable Fedora CoreOS image available in two variants
based on Universal Blue's [uCore](https://github.com/ublue-os/ucore). Both
variants support Linux x86-64 (`amd64`) and ARM64 (`arm64`, also called
`aarch64`), including AWS Graviton. They share the
[`ghcr.io/tdobrovolny/ubs_zidenice` package](https://github.com/tdobrovolny/ubs_zidenice/pkgs/container/ubs_zidenice).

| Variant | Upstream base | Update tag | Dated tags (UTC) |
| --- | --- | --- | --- |
| Zidenice | `ghcr.io/ublue-os/ucore:stable` | `latest` | `latest.YYYYMMDD`, `YYYYMMDD` |
| Zidenice Minimal | `ghcr.io/ublue-os/ucore-minimal:stable` | `minimal` | `minimal.YYYYMMDD` |

Existing deployments tracking `:latest` continue receiving the uCore variant.
Choose `:minimal` explicitly to use the uCore Minimal base. Before switching
an existing host, check whether it uses packages that uCore adds to the
Minimal base, such as ZFS, Samba, or NFS tooling. See
[Choosing an upstream image](https://projectucore.org/docs/images/).

See the [changelog](CHANGELOG.md) for notable changes by release.

## Image customizations

- Installs `duplicity` for backups, `btop`, `htop`, and `iotop` for monitoring,
  `mc` for file management, `ncdu` for disk usage analysis, and `ceph-common`
  for Ceph client utilities. Adds `ripgrep` (`rg`) for text search, `fd-find`
  (`fd`) for file search, and `fzf` for interactive fuzzy selection.
  For the packages inherited from the base image, see the official
  [uCore Stable package inventory (SBOM)](https://projectucore.org/docs/verification/#software-bill-of-materials).
- Appends `Zidenice` to `PRETTY_NAME` in `/usr/lib/os-release`. GitHub Actions
  and `just build` also append the UTC build timestamp.
- Runs `bootc container lint` as the final image build step.

The [Containerfile](Containerfile) defaults to uCore and accepts a
`BASE_IMAGE` override. Both variants install and check the same custom
RPMs listed in [build_files/packages.txt](build_files/packages.txt).

## Host management and observability

Both variants can serve as managed hosts for Ansible over SSH. With the
Python 3.15 supplied by the current images, use
[`ansible-core` 2.22 or later](https://docs.ansible.com/projects/ansible/latest/reference_appendices/release_and_maintenance.html)
on the control node. Use the SSH account provisioned for the host and set
`ansible_python_interpreter` to
`/usr/bin/python3` in the inventory if you want to select it explicitly.
The images include Python bindings for SELinux and firewalld, Requests,
Cryptography, and SELinux administration tools such as `semanage`.

Both variants include Consul, Prometheus Node Exporter, and Filebeat for log
collection. Consul comes from HashiCorp's Fedora repository, Filebeat from
Elastic's 9.x repository, and Node Exporter from Fedora. The vendor repositories
verify RPM signatures and are limited to their respective packages. The
scheduled RPM update check includes all three.

The `consul.service`, `prometheus-node-exporter.service`, and `filebeat.service`
units are disabled by default. Configure each service you intend to use,
including Filebeat inputs and its output, before starting it with
`sudo systemctl start <unit>`. Use `sudo systemctl enable --now <unit>` to
start it and explicitly opt in to starting it on future boots.
Consul's default data directory, `/opt/consul`, is provisioned in persistent
`/var` at boot.

## Automatic updates and manual reboots

Both variants inherit uCore's `AutomaticUpdatePolicy=stage`. On a host
tracking `:latest` or `:minimal`, `rpm-ostreed-automatic.timer` checks for
updates one hour after boot and one day after each check finishes. A pinned
digest or dated tag does not follow new releases. The updater downloads
and stages the image while the current deployment keeps running. It does
not request a reboot. The next normal reboot activates the staged image.

Check the effective policy, booted deployment (marked with a dot), pending
deployment and last automatic check with:

```sh
rpm-ostree status
systemctl list-timers rpm-ostreed-automatic.timer
journalctl -u rpm-ostreed-automatic.service -n 20
```

Expect `AutomaticUpdates: stage` and an active timer. Keep Zincati and
`bootc-fetch-apply-updates.timer` disabled to avoid automatic restarts.
When ready, run `sudo systemctl reboot`, then verify the booted version
with `rpm-ostree status`.

At boot, `zidenice-update-status.service` checks for the OSTree marker
`/run/ostree/staged-deployment` and refreshes two local indicators.
`zidenice-update-status.path` triggers the same check when the marker
changes. This includes manually staged changes. A previous deployment
kept for rollback alone does not trigger a reminder.

- New interactive SSH connections using PAM's message of the day show a
  manual reboot reminder while a deployment is staged. Sessions reusing
  an existing SSH connection can skip this message.
- Node Exporter's default textfile collector reads
  `/var/lib/prometheus/node-exporter/zidenice-update.prom`. The gauge
  `zidenice_update_staged` is `1` while staged and `0` otherwise.
  Enable Node Exporter as described above to expose it. If you override the
  textfile directories, keep `/var/lib/prometheus/node-exporter` in the list.

If an indicator looks stale, inspect
`journalctl -u zidenice-update-status.service` and compare with
`rpm-ostree status`.

## Container image releases

The [Build container image](.github/workflows/build.yml) workflow runs on pull
requests targeting `main`, pushes to `main`, manual dispatches, and daily at
05:08 UTC (`08 5 * * *`). Changes limited to READMEs, the changelog, or the
disk build workflow, script, and configuration are excluded from the push
trigger for container releases.
CI verifies the
index for each base against the [upstream public key](.github/keys/ucore.pub)
and builds from the verified platform digests on native amd64 and arm64
runners. Both variants use the same
[build and release workflow](.github/workflows/build-image-variant.yml).

On the first attempt of a scheduled run, CI compares both base digests for
each variant with its update tag. If they match, DNF checks the requested RPMs
and the dependencies added or upgraded by the image build against refreshed
repository metadata.
A newer RPM, a missing requested RPM, a missing layer inventory, or a
changed base digest on either architecture triggers a build for both.
A missing published variant triggers its initial build. If both architectures
are current for a variant, CI skips its rebuild and publication.
A repository refresh error fails the check. Updates to the rest of the system
arrive through new uCore base digests.

Pull requests build and boot both variants on both architectures without
publishing. Each architecture job has 45 minutes for the build and boot test,
including RPM downloads. Merging requires lint and the combined build and
boot check. For a publishing run on the default branch, CI signs the
candidate index and its platform manifests with Cosign using the
`SIGNING_SECRET` repository secret. Each runner pulls the candidate by
digest with the same trust policy used on deployed hosts, then runs the
[VM smoke tests](#vm-smoke-tests) in QEMU.
After both tests pass, CI promotes the tested digest and verifies the digest
and signature for each release tag listed above. The hosted arm64 test runs in
QEMU. Use the [AWS Graviton smoke test](#aws-graviton) to validate deployment
on EC2.

Use **Re-run failed jobs** in GitHub Actions after a transient CI failure,
or select the specific job affected. Fix reproducible test or lint failures
before running the checks again. For a release boot test, a job retry reuses
the signed digest from the successful candidate job and re-evaluates
publication after the test. An older build cannot replace a tag already
pointing to a newer build. On a pull request, the boot test shares its job
with the local container build, so a retry rebuilds that architecture.

```sh
gh run rerun RUN_ID --failed
gh run rerun RUN_ID --job JOB_ID
```

## Configure image signature verification

Use a trusted copy of this repository, including its [Cosign public key](cosign.pub).
On the target host, install the Zidenice trust rule before switching or rebasing.
The [configuration script](scripts/configure-image-trust.sh) requires Bash and `jq`.

```sh
sudo bash scripts/configure-image-trust.sh
```

The script enables Sigstore signature discovery for the Zidenice repository and
requires signatures from its key. The rule covers both variants and applies
to tags and digest references. It preserves other explicit policy rules and
backs up the original policy to `/etc/containers/policy.json.before-zidenice`
when it first changes it. The script removes any `insecureAcceptAnything`
entries from the global default and sets it to `reject` if no other entries
remain. Container pulls that relied on the permissive default need their own
policy rule. Review those rules before applying the change on a host that
runs other containers.
If you already configure this exact repository in `/etc/containers/registries.d/`,
consolidate its settings to avoid duplicate repository entries.
When using your own signed build, pass the config directory and your
registry repository without a tag or digest as arguments. The script uses
the public key in `cosign.pub` next to this README.

Resolve the tag to an immutable digest and verify that digest from the repository
root. You can run Skopeo and Cosign on a separate workstation and copy the
verified reference to the target host. After a successful verification, use the
printed reference exactly as shown for your first deployment.

```sh
repo=ghcr.io/tdobrovolny/ubs_zidenice
tag=latest  # Use minimal for Zidenice Minimal.
(
  manifest=$(mktemp) || exit 1
  trap 'rm -f -- "$manifest"' EXIT
  skopeo inspect --raw "docker://$repo:$tag" > "$manifest" &&
  digest=$(skopeo manifest-digest "$manifest") &&
  cosign verify --key cosign.pub "$repo@$digest" >/dev/null &&
  printf '%s\n' "$repo@$digest"
)
```

See the [bootc signature policy documentation](https://bootc.dev/bootc/security.html#container-image-verification)
and [uCore rebasing guide](https://projectucore.org/docs/rebasing/).

## Switch an existing bootc system

For a fresh installation, see [Boot directly with Ignition](#boot-directly-with-ignition).

After configuring trust and verifying the digest, set `image` on the target host
to the printed `ghcr.io/tdobrovolny/ubs_zidenice@sha256:…` reference and stage it.

```sh
sudo bootc switch --enforce-container-sigpolicy "$image" &&
  sudo bootc status
```

Reboot once the staged deployment appears. Run `sudo bootc status` to confirm
the booted deployment. Then opt in to updates by switching to the signed
release tag under the same policy. Set `tag` to the same variant you verified.

```sh
tag=latest  # Use minimal for Zidenice Minimal.
sudo bootc switch --enforce-container-sigpolicy \
  "ghcr.io/tdobrovolny/ubs_zidenice:$tag" &&
  sudo bootc status
```

Reboot into the staged deployment and confirm that it tracks the chosen tag.
Check [automatic updates](#automatic-updates-and-manual-reboots) or run
`sudo bootc upgrade` to stage an update manually. See the
[bootc upgrade and rollback guide](https://bootc.dev/bootc/upgrades.html).

## AWS Graviton

Start a Graviton EC2 instance, such as a `t4g.micro`, using the official
Fedora CoreOS Stable ARM64 AMI for your region. For example, look up the AMI for
Frankfurt (`eu-central-1`) in Fedora's stream metadata.

```sh
region=eu-central-1
curl -fsSL https://builds.coreos.fedoraproject.org/streams/stable.json |
  jq -er --arg region "$region" '.architectures.aarch64.images.aws.regions[$region].image'
```

Follow the [Fedora CoreOS AWS guide](https://docs.fedoraproject.org/en-US/fedora-coreos/provisioning-aws/)
to launch the instance and connect as `core`. Supply Ignition as EC2 user data
if you need host configuration at first boot. The instance needs access to GHCR.
Confirm `uname -m` reports `aarch64`. Follow
[Configure image signature verification](#configure-image-signature-verification)
to install the policy on the instance and resolve and verify the image digest.
Set `image` to the verified digest reference and use the signed rpm-ostree
transport on the stock Fedora CoreOS AMI.

```sh
sudo rpm-ostree rebase "ostree-image-signed:docker://$image" &&
  sudo rpm-ostree status
```

Reboot after the rebase succeeds and confirm the booted image with
`sudo rpm-ostree status`. Then rebase to the same variant's signed release tag
to track production updates.

```sh
tag=latest  # Use minimal for Zidenice Minimal.
sudo rpm-ostree rebase \
  "ostree-image-signed:docker://ghcr.io/tdobrovolny/ubs_zidenice:$tag" &&
  sudo rpm-ostree status
```

Reboot and confirm the booted deployment tracks the chosen signed tag.
Use `sudo rpm-ostree upgrade` for subsequent updates on this installation path.

To publish a build from `main` for Graviton smoke testing, dispatch the build
workflow with the test-tag option. The default test variant is uCore.

```sh
gh workflow run build.yml --ref main -f publish_graviton_test=true
gh workflow run build.yml --ref main -f publish_graviton_test=true \
  -f graviton_test_variant=minimal
```

The workflow summary lists the digest and the run-specific
`graviton-test-<run-id>-<attempt>` or
`minimal-graviton-test-<run-id>-<attempt>` tag. Set `tag` to that run-specific
tag when resolving and verifying the digest, then rebase to the verified
digest. Keep that deployment pinned during the smoke test. The moving tags
`:graviton-test` and `:minimal-graviton-test` follow the most recent successful
test build for each variant.

For repeatable launches from your own private AMI, AWS can create an image
from an EC2 instance after you verify that Zidenice boots. Use a dedicated
builder instance with only the files and configuration you intend to clone.
See [Create an EBS-backed AMI](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/creating-an-ami-ebs.html).

## Build locally

From the repository root on an x86-64 or ARM64 Linux host with Podman and
`just`, run the build for the variant you need. Upstream signature
verification is part of the CI workflow.

```sh
just build          # localhost/ubs_zidenice:latest
just build-minimal  # localhost/ubs_zidenice:minimal
```

The `build` recipe uses the Minimal base when the target tag is `minimal`,
including when selected with `DEFAULT_TAG=minimal`. To build with Podman
directly, pass the timestamp explicitly.

```sh
podman build \
  --pull=newer \
  --build-arg "BUILD_TIMESTAMP=$(date -u +'%Y-%m-%dT%H:%M:%SZ')" \
  --tag localhost/ubs_zidenice:latest .
```

For a direct Minimal build, add
`--build-arg BASE_IMAGE=ghcr.io/ublue-os/ucore-minimal:stable`
and use `--tag localhost/ubs_zidenice:minimal`.

## VM smoke tests

The PR and signed candidate checks boot a fresh bootc installation for each
variant on amd64 and arm64. They check the requested RPMs, import the Python
bindings used for Ansible management, and verify that the three observability
services are installed, disabled and inactive. Both image variants give
`systemd-nsresourced` 180 seconds for early boot and start `systemd-sysusers`
after it. The CI fresh-install tests verify the effective timeout and the
observed order. Both fresh-install and lifecycle
tests check the automatic update policy and timers. In the disposable VM they
stage a kernel argument change and cancel it, verifying that the reboot
reminder appears and clears and the gauge changes from 0 to 1 and back to 0.
They check a fresh interactive SSH login and scrape Node Exporter on
loopback. They exercise Docker with Docker Compose and Podman with
`podman-compose` on each variant.
For each engine, they run the engine and Compose version commands, engine
info, a direct Alpine container, and an Alpine Compose service. Both launch
paths must print the expected message. The VM also checks SELinux enforcing
and each engine's container process label, verifies firewalld can block and
allow traffic from a separate network namespace, and answers a guest-agent
ping from QEMU.

Both VM tests print the QEMU version, host architecture, acceleration
(KVM or TCG), CPU model and time spent waiting for SSH. If the check fails,
the log distinguishes a running VM from a QEMU process that exited.
The last 150 lines of the serial console appear in the job log. PR and
signed candidate jobs also retain the full console as a
`serial-<variant>-<arch>-<attempt>` artifact for seven days when available.
For local failures, set `SMOKE_SERIAL_LOG="$PWD/serial.log"` before running
either script (export it or prefix the command). Use a new path for each
test to avoid overwriting an earlier log.

Run the same fresh-install test locally from the repository root. It needs
QEMU with UEFI firmware, `jq`, Python 3, OpenSSH, and root access for Podman,
loop devices and filesystem tools (`sfdisk`, `mkfs.vfat`, `mkfs.ext4`,
`mkfs.btrfs`). The guest needs internet access to pull Alpine.

```sh
arch=amd64  # Use arm64 on an ARM host.
just build
podman save localhost/ubs_zidenice:latest | sudo podman load
bash scripts/smoke-bootc.sh localhost/ubs_zidenice:latest "$arch"

just build-minimal
podman save localhost/ubs_zidenice:minimal | sudo podman load
bash scripts/smoke-bootc.sh localhost/ubs_zidenice:minimal "$arch"
```

Use the lifecycle test to start from a Fedora CoreOS Stable QEMU image.
It needs a matching architecture, the same QEMU, UEFI, `jq`, Python and SSH
tools, plus `qemu-img`, Podman and sufficient space for an overlay and the
local registry. It runs without host root access. Both VM tests use KVM when
available and software emulation otherwise.

```sh
mkdir -p output/fcos
coreos-installer download -s stable -p qemu -f qcow2.xz --decompress -C output/fcos
fcos='output/fcos/REPLACE-WITH-DOWNLOADED-FILENAME.qcow2'
bash scripts/smoke-lifecycle.sh "$fcos" "$arch" podman localhost/ubs_zidenice:minimal
```

The command above rebases stock Fedora CoreOS directly to the candidate with
`rpm-ostree`, confirms the booted image digest, and exercises the runtime,
firewall and guest agent. To test upgrading, give the script a previous image
of the same variant already in local Podman storage. Use a verified release
digest from [Configure image signature verification](#configure-image-signature-verification).

```sh
podman pull "$image"  # Set image to the previous verified latest release digest.
bash scripts/smoke-lifecycle.sh "$fcos" "$arch" docker \
  localhost/ubs_zidenice:latest "$image"
```

In this mode the VM rebases to the previous release, writes data to a named
volume and adds a permanent firewall rule. The test advances the registry
tag, runs `rpm-ostree upgrade` and reboots into the candidate, then rolls back
and reboots into the previous image. It checks the booted digests, the original
volume contents, and the firewall rule after both reboots. Choose `docker` or
`podman` for the lifecycle test on either variant. The lifecycle registry uses
HTTP over QEMU's local user network for the test images. Signature verification
for releases remains in the signed candidate workflow.

## Lint and pre-commit checks

Install [prek](https://prek.j178.dev/), [actionlint](https://github.com/rhysd/actionlint),
[ShellCheck](https://www.shellcheck.net/), [just](https://just.systems/), and
Python 3 on your PATH. From the repository root, run:

```sh
prek install
prek run --all-files
```

The Git hook runs read-only checks based on staged files. The
[Lint workflow](.github/workflows/lint.yml) runs the same checks over all
tracked files on pull requests and pushes to `main`. The first run downloads
the managed hooks. The Renovate check also fetches its JSON schema.

The checks cover YAML, JSON, TOML, Markdown, the Renovate JSON5 config, GitHub
Actions workflows, shell scripts, Justfiles, and the changelog format. They
also flag merge conflict markers, large files, private keys, and likely
credentials. Local credential files such as `cosign.key` are rejected by
filename.

To normalize line endings to LF, remove trailing whitespace, and fix final
newlines, run the manual hook:

```sh
prek run --stage manual --all-files fix-whitespace
```

The fixer preserves Markdown hard line breaks. Review and stage the fixes
before committing. Run `just fix` if the Justfile formatting check fails.

To update hook repositories while keeping their revisions pinned to commit
SHAs, run:

```sh
prek update --freeze
prek run --all-files
```

Review the changed revisions before committing. If an updated public commit
SHA is flagged by Detect Secrets, verify it against the upstream release and
restore the inline `# pragma: allowlist secret` comment on that revision.

## Maintaining the changelog

Update [CHANGELOG.md](CHANGELOG.md) in the same pull request as any notable
change to the images, deployment, compatibility, security, or operator
workflow. Write a short entry under `Unreleased` that describes the effect
for users or maintainers. Group entries under the applicable
[Keep a Changelog 1.1.0 categories](https://keepachangelog.com/en/1.1.0/)
(`Added`, `Changed`, `Deprecated`, `Removed`, `Fixed`, `Security`). Omit empty
categories, routine dependency bumps, and internal changes without an
observable effect.

When recording a release, verify the published dated image tag and its source
revision. Move the entries included in that revision into a new section
immediately below `Unreleased`. Use the `YYYYMMDD` tag (or `minimal.YYYYMMDD`
for a Minimal-only milestone) and the UTC publication date in `YYYY-MM-DD`
format. Update the reference links to compare source revisions and point
`Unreleased` from the last recorded revision to `main`. A scheduled rebuild
without notable project changes needs no new section.

Run `prek run check-changelog --all-files` to check headings, release dates
and order, categories, and release reference links. GitHub Actions runs the
same hook in [Lint](.github/workflows/lint.yml). Review the presence and
wording of entries as part of the pull request review.

## Disk images

The local disk recipes use privileged Podman via `sudo`. QCOW2 and RAW use
the unified Image Builder CLI pinned by digest. Anaconda ISO uses its
`bootc-image-builder` compatibility entry point with Fedora's RPM tools
and downloads the installer packages with OSBuild's curl source. Set
`BIB_IMAGE` to override the ISO builder locally. QCOW2 and RAW default to the
locally built image above. Use the published image to build an ISO that
tracks updates from GHCR after installation. To build a local disk that tracks
GHCR, pull the published tag into rootful Podman and pass it to the disk recipe.

```sh
just build-qcow2
just build-raw
just build-iso ghcr.io/tdobrovolny/ubs_zidenice latest
```

For Minimal, run `just build-minimal` and use the `minimal` tag explicitly.

```sh
just build-qcow2 localhost/ubs_zidenice minimal
just build-raw localhost/ubs_zidenice minimal
just build-iso ghcr.io/tdobrovolny/ubs_zidenice minimal
```

| Format | `latest` output | `minimal` output |
| --- | --- | --- |
| QCOW2 (XFS) | `output/qcow2/disk-xfs.qcow2` | `output/minimal/qcow2/disk-xfs.qcow2` |
| QCOW2 (Btrfs) | `output/qcow2/disk-btrfs.qcow2` | `output/minimal/qcow2/disk-btrfs.qcow2` |
| RAW (XFS) | `output/image/disk-xfs.raw` | `output/minimal/image/disk-xfs.raw` |
| RAW (Btrfs) | `output/image/disk-btrfs.raw` | `output/minimal/image/disk-btrfs.raw` |
| Anaconda ISO | `output/bootiso/install.iso` | `output/minimal/bootiso/install.iso` |

The `rebuild-qcow2` and `rebuild-raw` recipes also accept the local image and
tag and rebuild the selected container first. Build the ISO from GHCR when
installing hosts that should use the registry for updates.

QCOW2 and RAW use [disk_config/disk.toml](disk_config/disk.toml) with the
CoreOS partition layout and its labels for early boot. The root partition
is at least 10 GiB and uses XFS by default. The boot partition uses ext4.
To build with Btrfs, set `ROOT_FS=btrfs` and use a Zidenice container image
that includes the Btrfs layout. The build host needs Btrfs kernel support
and `btrfs-progs`. Building Btrfs QCOW2 also needs `qemu-img`. The disk
recipes include the filesystem in the filename so both builds can share
the output directory. Set the same `ROOT_FS` when using a VM recipe.

```sh
ROOT_FS=btrfs just build-qcow2
ROOT_FS=btrfs just build-raw localhost/ubs_zidenice minimal
```

To build both filesystems in both disk formats for the default tag, run

```sh
for fs in xfs btrfs; do
  ROOT_FS=$fs just build-qcow2
  ROOT_FS=$fs just build-raw
done
```

CI checks QCOW2 integrity and boots both disk formats with XFS and Btrfs to
verify provisioning and the following reboot. The Btrfs tests use the
container built from the pull request for both Zidenice variants.

[disk_config/iso.toml](disk_config/iso.toml) configures an interactive
Anaconda installer. The ISO embeds the bootc image passed to the builder.

### Boot directly with Ignition

QCOW2 and RAW boot straight into the selected Zidenice variant. On the first
boot, GRUB enables Ignition using a marker in the boot partition. CoreOS
removes the marker after provisioning. Supply a fresh writable copy or
overlay of the disk for each machine, and pass an Ignition JSON file with
an SSH key for `core`. If your existing Butane config includes a unit that
rebases Fedora CoreOS to Zidenice, remove that unit from the config for these
disk images.

For QEMU or KVM, attach the disk and pass the config through `fw_cfg`. The
following example uses libvirt and a QCOW2 overlay on an amd64 host.

```sh
qemu-img create -f qcow2 -F qcow2 \
  -b "$PWD/output/qcow2/disk-xfs.qcow2" zidenice-vm.qcow2
virt-install --name zidenice --memory 4096 --vcpus 4 --boot uefi \
  --osinfo detect=on,require=off --import \
  --disk "$PWD/zidenice-vm.qcow2,format=qcow2" \
  --qemu-commandline="-fw_cfg name=opt/com.coreos/config,file=$PWD/config.ign"
```

Use the corresponding `disk-btrfs.qcow2` for Btrfs. For RAW, use `-F raw`
and the corresponding disk in `output/image` as the base for the overlay.
After SSH login, run `sudo bootc status` to see which image booted and which
repository it tracks.

For bare metal, build a RAW image with `IGNITION_PLATFORM=metal just build-raw`.
From a Linux environment with [CoreOS Installer](https://coreos.github.io/coreos-installer/cmd/install/),
write the RAW image and embed your config in the same step. The command
overwrites the selected disk. Replace `/dev/disk/by-id/TARGET` with its exact
device path. Use `--insecure` for a locally built RAW image you already trust
because it has no Fedora CoreOS detached signature.

```sh
sudo coreos-installer install --insecure \
  --image-file output/image/disk-xfs.raw --ignition-file config.ign \
  /dev/disk/by-id/TARGET
```

Reboot from the target disk to provision Zidenice.

### Build disk images in GitHub Actions

The [Build disk images](.github/workflows/build-disk.yml) workflow runs
independently of container releases and builds on amd64. On manual dispatch,
choose `ucore` (the default, using `:latest`) or `minimal` (using `:minimal`).
The workflow resolves and verifies the signed container digest once. All
formats and individual job retries use that digest. Supply the optional
`digest` input to rebuild from an exact signed image in the project registry.
The installed system keeps the selected release tag for future bootc updates.
Pull requests that change the listed disk build files build from both
published variants and also build and verify RAW.

```sh
gh workflow run build-disk.yml --ref main -f variant=minimal -f digest=sha256:DIGEST
```

Replace `DIGEST` with the 64 hexadecimal digits from the release summary.
Manual runs upload `zidenice-qcow2-xfs` and `zidenice-anaconda-iso` as separate
GitHub Actions artifacts by default. Minimal runs use `zidenice-minimal-qcow2-xfs`
and `zidenice-minimal-anaconda-iso`. With S3 enabled and the `S3_*` secrets
configured, manual runs upload the outputs to the configured bucket. Minimal
outputs go under the `minimal/` prefix.

## License

[Apache License 2.0](LICENSE). The build setup originated from the
[Universal Blue image template](https://github.com/ublue-os/image-template).
