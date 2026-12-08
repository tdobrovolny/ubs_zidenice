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

## Container image releases

The [Build container image](.github/workflows/build.yml) workflow runs on pull
requests targeting `main`, pushes to `main`, manual dispatches, and daily at
05:08 UTC (`08 5 * * *`). README-only pushes are excluded. CI verifies the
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
boot check. For a publishing run on the default branch, CI signs a candidate
index with Cosign using the `SIGNING_SECRET` repository secret and boots that
exact digest in amd64 and arm64 QEMU guests. Each guest checks that the
requested RPMs are installed.
After both tests pass, CI promotes the tested digest and verifies the digest
and signature for each release tag listed above. The hosted arm64 test runs in
QEMU. Use the [AWS Graviton smoke test](#aws-graviton) to validate deployment
on EC2.

## Configure image signature verification

Use a trusted copy of this repository, including its [Cosign public key](cosign.pub).
On the target host, install the Zidenice trust rule before switching or rebasing.
The [configuration script](scripts/configure-image-trust.sh) requires Bash and `jq`.

```sh
sudo bash scripts/configure-image-trust.sh
```

The script enables Sigstore signature discovery for the Zidenice repository and
requires signatures from its key. It preserves other explicit policy rules and
backs up the original policy to `/etc/containers/policy.json.before-zidenice`
when it first changes it. The script removes any `insecureAcceptAnything`
entries from the global default and sets it to `reject` if no other entries
remain. Container pulls that relied on the permissive default need their own
policy rule. Review those rules before applying the change on a host that
runs other containers.
If you already configure this exact repository in `/etc/containers/registries.d/`,
consolidate its settings to avoid duplicate repository entries.

Resolve the tag to an immutable digest and verify that digest from the repository
root. You can run Skopeo and Cosign on a separate workstation and copy the
verified reference to the target host. After a successful verification, use the
printed reference exactly as shown for your first deployment.

```sh
repo=ghcr.io/tdobrovolny/ubs_zidenice
tag=latest
digest=$(skopeo inspect --format '{{.Digest}}' "docker://$repo:$tag") &&
  image="$repo@$digest" &&
  cosign verify --key cosign.pub "$image" >/dev/null &&
  printf '%s\n' "$image"
```

The same trust policy applies to both variants. Set `tag=minimal` in the
verification commands and use the `:minimal` update tag in the deployment
commands below to opt into Minimal.

See the [bootc signature policy documentation](https://bootc.dev/bootc/security.html#container-image-verification)
and [uCore rebasing guide](https://projectucore.org/docs/rebasing/).

## Switch an existing bootc system

After configuring trust and verifying the digest, set `image` on the target host
to the printed `ghcr.io/tdobrovolny/ubs_zidenice@sha256:…` reference and stage it.

```sh
sudo bootc switch --enforce-container-sigpolicy "$image" &&
  sudo bootc status
```

Reboot once the staged deployment appears. Run `sudo bootc status` to confirm
the booted deployment. Then opt in to updates by switching to the signed
release tag under the same policy.

```sh
sudo bootc switch --enforce-container-sigpolicy \
  ghcr.io/tdobrovolny/ubs_zidenice:latest &&
  sudo bootc status
```

Reboot into the staged deployment and confirm that it tracks `:latest`. Use
`sudo bootc upgrade` for subsequent updates. See the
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
`sudo rpm-ostree status`. Then rebase to the signed release tag to track
production updates.

```sh
sudo rpm-ostree rebase \
  ostree-image-signed:docker://ghcr.io/tdobrovolny/ubs_zidenice:latest &&
  sudo rpm-ostree status
```

Reboot and confirm the booted deployment tracks the signed `:latest` reference.
Use `sudo rpm-ostree upgrade` for subsequent updates on this installation path.

To publish a uCore build from `main` for Graviton smoke testing, dispatch the build
workflow with the test-tag option.

```sh
gh workflow run build.yml --ref main -f publish_graviton_test=true
```

The workflow summary lists the digest and the run-specific
`graviton-test-<run-id>-<attempt>` tag. Set `tag` to that run-specific tag
when resolving and verifying the digest, then rebase to the verified digest.
Keep that deployment pinned during the smoke test by skipping the rebase to
`:latest`. The moving tag `ghcr.io/tdobrovolny/ubs_zidenice:graviton-test` follows
the most recent successful test build.

For repeatable launches from your own private AMI, AWS can create an image
from an EC2 instance after you verify that Zidenice boots. Use a dedicated
builder instance with only the files and configuration you intend to clone.
See [Create an EBS-backed AMI](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/creating-an-ami-ebs.html).

## Build locally

From the repository root on an x86-64 or ARM64 Linux host with Podman and
`just`, run the local build. Podman pulls the base image named in the
Containerfile. Upstream signature verification is part of the CI workflow.

```sh
just build
```

This creates `localhost/ubs_zidenice:latest`. To build with Podman directly,
pass the timestamp explicitly.

```sh
podman build \
  --pull=newer \
  --build-arg "BUILD_TIMESTAMP=$(date -u +'%Y-%m-%dT%H:%M:%SZ')" \
  --tag localhost/ubs_zidenice:latest .
```

Run `just build-minimal` to create `localhost/ubs_zidenice:minimal`. For a
direct Podman build, add `--build-arg BASE_IMAGE=ghcr.io/ublue-os/ucore-minimal:stable`
and use `--tag localhost/ubs_zidenice:minimal`.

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
Actions workflows, shell scripts, and Justfiles. They also flag merge conflict
markers, large files, private keys, and likely credentials. Local credential
files such as `cosign.key` are rejected by filename.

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

## Disk images

The local disk recipes use privileged Podman via `sudo`. QCOW2 and RAW use
the unified Image Builder CLI pinned by digest. Anaconda ISO uses its
`bootc-image-builder` compatibility entry point with Fedora's RPM tools
and downloads the installer packages with OSBuild's curl source. Set
`BIB_IMAGE` to override the ISO builder locally. QCOW2 and RAW default to the
locally built image above. Use the published image to build an ISO that
tracks updates from GHCR after installation.

```sh
just build-qcow2
just build-raw
just build-iso ghcr.io/tdobrovolny/ubs_zidenice latest
```

To build a disk from the local Minimal image, run `just build-minimal` and
pass `localhost/ubs_zidenice minimal` to `just build-qcow2` or
`just build-raw`. For a published Minimal ISO, pass
`ghcr.io/tdobrovolny/ubs_zidenice minimal` to `just build-iso`.

| Format | Output |
| --- | --- |
| QCOW2 | `output/qcow2/disk.qcow2` |
| RAW | `output/image/disk.raw` |
| Anaconda ISO | `output/bootiso/install.iso` |

QCOW2 and RAW use [disk_config/disk.toml](disk_config/disk.toml) with a Btrfs
root subvolume on a partition of at least 10 GiB. CI checks the actual Btrfs
filesystem size of both formats and verifies QCOW2 integrity.
[disk_config/iso.toml](disk_config/iso.toml) configures an interactive
Anaconda installer. The ISO embeds the bootc image passed to the builder.

The [Build disk images](.github/workflows/build-disk.yml) workflow defaults
to the published `:latest` image on an amd64 runner. Select `minimal` on
manual dispatch to use `:minimal`. The workflow runs on manual dispatch and
on pull requests that touch the disk build files listed in the workflow.
Pull request runs also build and verify RAW.
Manual runs upload `zidenice-qcow2` and `zidenice-anaconda-iso` as separate
GitHub Actions artifacts by default. Minimal runs use `zidenice-minimal-qcow2`
and `zidenice-minimal-anaconda-iso`. With S3 enabled and the `S3_*` secrets
configured, manual runs upload the outputs to the configured bucket. Minimal
outputs go under the `minimal/` prefix.

## License

[Apache License 2.0](LICENSE). The build setup originated from the
[Universal Blue image template](https://github.com/ublue-os/image-template).
