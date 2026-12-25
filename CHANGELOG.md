# Changelog

This file records notable changes to Zidenice and its build and deployment
tooling. It follows [Keep a Changelog 1.1.0](https://keepachangelog.com/en/1.1.0/).
Release headings use published image tags as milestones. The dates are UTC,
and the links compare the corresponding source revisions.

## [Unreleased]

### Added

- Document notable changes and check the changelog format in pre-commit and CI.
- Boot Zidenice directly from QCOW2 and RAW disks and apply Ignition on the
  first boot. Test provisioning and reboot for both variants in CI.
- Select Btrfs for direct-boot disks with `ROOT_FS=btrfs`. XFS is the default.
- Include the root filesystem in QCOW2 and RAW filenames so XFS and Btrfs
  builds can coexist in the same output directory.

### Fixed

- Give namespace resource initialization 180 seconds and start system user
  setup after it, avoiding early-boot timeouts on slow ARM64 VMs.

## [20261224] - 2026-12-24

### Added

- Show a reboot reminder at interactive SSH login when an OSTree deployment
  is staged. On hosts with Node Exporter enabled, expose the same state as
  the `zidenice_update_staged` gauge. Both indicators clear when the staged
  deployment is applied or canceled. [PR #35]
- Verify automatic update staging, the SSH reminder, and the Node Exporter
  gauge in fresh-install and lifecycle VM smoke tests. [PR #35]

## [minimal.20261223] - 2026-12-24

### Added

- Allow manual disk builds to use an explicitly selected signed image digest.
  [PR #34]

### Changed

- Run disk builds independently of image publication. Resolve and verify
  the signed image digest once so both disk formats and job retries use the
  same image while installed hosts continue tracking their update tag. [PR #34]

## [20261222] - 2026-12-22

### Added

- Report QEMU version, acceleration, CPU model, and boot timing in VM checks.
  Show the serial console tail and retain the full log in CI on failure.
  [PR #33]

## [20261209] - 2026-12-09

### Added

- Include Python bindings and administrative tools for Ansible-managed hosts.
- Ship Consul, Prometheus Node Exporter, and Filebeat disabled by default in
  both variants. Check their RPMs for scheduled updates and provision Consul's
  persistent data directory at boot. [PR #28]
- Test Docker, Podman, their Compose tools, SELinux, firewalld, and the QEMU
  guest agent in VM smoke tests. Add an OS lifecycle test for rebasing, upgrading,
  and rolling back while checking persistent data and firewall rules.

### Fixed

- Disable the unused QEMU network boot ROM during smoke tests.

## [20261208] - 2026-12-09

### Added

- Publish Zidenice Minimal on amd64 and arm64 alongside the standard uCore
  variant. Track it with `minimal` and `minimal.YYYYMMDD`, with separate disk
  output paths and Graviton test tags. [PR #25] [PR #26]
- Include `ripgrep`, `fd-find`, and `fzf` for searching and selecting files.
  [PR #23]

### Changed

- Build RAW disk images with Image Builder, verify the root filesystem size,
  and exercise both variants in disk build CI. [PR #24] [PR #26]

### Fixed

- Resolve Anaconda installer RPMs through OSBuild's curl source and supply
  storage volumes for the legacy ISO command. [PR #24]

### Security

- Sign both platform manifests in addition to the multi-architecture index.
  Apply the deployment trust policy when testing candidate pulls. [PR #26]

## [20261207] - 2026-12-07

### Added

- Build ARM64 images and provide run-specific AWS Graviton test tags.
  [PR #16] [PR #20]
- Include `btop` for system monitoring. [PR #21]
- Add read-only repository lint checks and optional local formatting fixes.

### Changed

- Build QCOW2 images with Image Builder. [PR #19]
- Run scheduled image checks daily at 05:08 UTC. [PR #22]
- Skip scheduled rebuilds when the verified upstream image and the layered
  RPMs are current, checking dependencies added or upgraded by previous
  builds. [PR #15] [PR #20]

### Fixed

- Keep the uCore variant identity in `os-release` and show the Zidenice UTC
  build timestamp. [PR #14]

### Security

- Require signed Zidenice images in the documented deployment and update
  flow. Build from verified upstream digests and promote signed candidate
  images only after both architectures pass the QEMU boot checks. [PR #22]

## [20260510] - 2026-05-10

### Added

- Publish the initial uCore-based Zidenice image with `duplicity`, `htop`,
  `iotop`, `mc`, `ncdu`, and Ceph client tools.

### Changed

- Set the default disk size to 10 GiB and schedule weekly image builds.

[unreleased]: https://github.com/tdobrovolny/ubs_zidenice/compare/f848ea2...main
[20261224]: https://github.com/tdobrovolny/ubs_zidenice/compare/e350270...f848ea2
[minimal.20261223]: https://github.com/tdobrovolny/ubs_zidenice/compare/f87b878...e350270
[20261222]: https://github.com/tdobrovolny/ubs_zidenice/compare/c14833a...f87b878
[20261209]: https://github.com/tdobrovolny/ubs_zidenice/compare/68c4b36...c14833a
[20261208]: https://github.com/tdobrovolny/ubs_zidenice/compare/8c10cf4...68c4b36
[20261207]: https://github.com/tdobrovolny/ubs_zidenice/compare/45168d4...8c10cf4
[20260510]: https://github.com/tdobrovolny/ubs_zidenice/tree/45168d4
[PR #14]: https://github.com/tdobrovolny/ubs_zidenice/pull/14
[PR #15]: https://github.com/tdobrovolny/ubs_zidenice/pull/15
[PR #16]: https://github.com/tdobrovolny/ubs_zidenice/pull/16
[PR #19]: https://github.com/tdobrovolny/ubs_zidenice/pull/19
[PR #20]: https://github.com/tdobrovolny/ubs_zidenice/pull/20
[PR #21]: https://github.com/tdobrovolny/ubs_zidenice/pull/21
[PR #22]: https://github.com/tdobrovolny/ubs_zidenice/pull/22
[PR #23]: https://github.com/tdobrovolny/ubs_zidenice/pull/23
[PR #24]: https://github.com/tdobrovolny/ubs_zidenice/pull/24
[PR #25]: https://github.com/tdobrovolny/ubs_zidenice/pull/25
[PR #26]: https://github.com/tdobrovolny/ubs_zidenice/pull/26
[PR #28]: https://github.com/tdobrovolny/ubs_zidenice/pull/28
[PR #33]: https://github.com/tdobrovolny/ubs_zidenice/pull/33
[PR #34]: https://github.com/tdobrovolny/ubs_zidenice/pull/34
[PR #35]: https://github.com/tdobrovolny/ubs_zidenice/pull/35
