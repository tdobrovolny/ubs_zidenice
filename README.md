# Zidenice

Zidenice is a custom bootable Fedora CoreOS image based on Universal Blue's
[uCore](https://github.com/ublue-os/ucore) stable image
(`ghcr.io/ublue-os/ucore:stable`). The project builds Linux x86-64 (`amd64`)
and ARM64 (`arm64`, also called `aarch64`), including for AWS Graviton.
Both architectures use `ghcr.io/tdobrovolny/ubs_zidenice:latest` on the
[GitHub Container Registry](https://github.com/tdobrovolny/ubs_zidenice/pkgs/container/ubs_zidenice).

## Image customizations

- Installs `duplicity` for backups, `htop` and `iotop` for monitoring, `mc`
  for file management, `ncdu` for disk usage analysis, and `ceph-common`
  for Ceph client utilities.
  For the packages inherited from the base image, see the official
  [uCore Stable package inventory (SBOM)](https://projectucore.org/docs/verification/#software-bill-of-materials).
- Appends `Zidenice` to `PRETTY_NAME` in `/usr/lib/os-release`. GitHub Actions
  and `just build` also append the UTC build timestamp.
- Runs `bootc container lint` as the final image build step.

The base image is set in the [Containerfile](Containerfile), and the package
list is in [build_files/build.sh](build_files/build.sh).

## Switch an existing bootc system

On a compatible bootc host, stage the published image for the next boot.

```sh
sudo bootc status
sudo bootc switch ghcr.io/tdobrovolny/ubs_zidenice:latest
sudo bootc status
```

Reboot once the staged deployment appears, then run `sudo bootc status` again
to confirm the booted image. Use `sudo bootc upgrade` to fetch subsequent updates
from the tracked image reference. See the [bootc upgrade and rollback guide](https://bootc.dev/bootc/upgrades.html).

To verify the published image signature before switching, run Cosign from the
repository root with the project's [public key](cosign.pub).

```sh
cosign verify --key cosign.pub ghcr.io/tdobrovolny/ubs_zidenice:latest
```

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
Confirm `uname -m` reports `aarch64`. On the stock Fedora CoreOS AMI,
verify the image signature with the repo's `cosign.pub`, then stage the
image with `rpm-ostree rebase`.

```sh
image=ghcr.io/tdobrovolny/ubs_zidenice:latest
cosign verify --key cosign.pub "$image"
sudo rpm-ostree rebase "ostree-unverified-registry:$image"
```

Reboot after the rebase succeeds, then check that `sudo bootc status` shows
Zidenice as the booted image.

To publish a build for Graviton smoke testing, dispatch the build workflow
with the test-tag option.

```sh
gh workflow run build.yml --ref main -f publish_graviton_test=true
```

To test changes on the `test/graviton` branch before merging, use
`--ref test/graviton` in the same command.
The workflow summary lists the digest and the run-specific
`graviton-test-<run-id>-<attempt>` tag. Set `image` to that tagged image
before running the verification and rebase commands to test a specific build.
`ghcr.io/tdobrovolny/ubs_zidenice:graviton-test` follows the most recent
successful test build.

For repeatable launches from your own private AMI, AWS can create an image
from an EC2 instance after you verify that Zidenice boots. Use a dedicated
builder instance with only the files and configuration you intend to clone.
See [Create an EBS-backed AMI](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/creating-an-ami-ebs.html).

## Build locally

From the repository root on an x86-64 or ARM64 Linux host with Podman and
`just`, run the local build.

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

The local disk recipes use Bootc Image Builder with privileged Podman via
`sudo`. QCOW2 and RAW use the locally built image above. To build an ISO that
tracks updates from GHCR after installation, use the published image.

```sh
just build-qcow2
just build-raw
just build-iso ghcr.io/tdobrovolny/ubs_zidenice latest
```

| Format | Output |
| --- | --- |
| QCOW2 | `output/qcow2/disk.qcow2` |
| RAW | `output/image/disk.raw` |
| Anaconda ISO | `output/bootiso/install.iso` |

QCOW2 and RAW use Btrfs and [disk_config/disk.toml](disk_config/disk.toml),
which specifies a minimum root filesystem size of 10 GiB.
[disk_config/iso.toml](disk_config/iso.toml) configures an interactive
Anaconda installer. The ISO embeds the bootc image passed to the builder.

The manual [Build disk images](.github/workflows/build-disk.yml) workflow
uses the published `:latest` image on an amd64 runner. It uploads
`zidenice-qcow2` and `zidenice-anaconda-iso` as separate GitHub Actions
artifacts by default. With S3 enabled and the `S3_*` secrets configured, it
uploads the build outputs to the configured bucket.

## Builds and publishing

The [Build container image](.github/workflows/build.yml) workflow runs on pull
requests and pushes to `main`, by manual dispatch, and on Sundays at 05:08 UTC.
README-only pushes are excluded. CI resolves the uCore manifest digest for
each architecture and builds each image on a native runner. On the first
attempt of a scheduled run, it skips the build when the base digests for both
architectures match the ones recorded in `:latest`.

Production publishing runs on the default branch outside pull requests. After
both builds succeed, the workflow signs the multi-architecture index with Cosign
using the `SIGNING_SECRET` repository secret and publishes it as `latest`,
`latest.YYYYMMDD`, and `YYYYMMDD`.

## License

[Apache License 2.0](LICENSE). The build setup originated from the
[Universal Blue image template](https://github.com/ublue-os/image-template).
