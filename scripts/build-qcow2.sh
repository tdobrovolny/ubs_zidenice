#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )); then
    printf 'Usage: %s <image-in-rootful-podman-storage> <output-directory>\n' "${0##*/}" >&2
    exit 2
fi

image=$1
output=$2
script_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
blueprint="$script_dir/../disk_config/qcow2.toml"
builder=ghcr.io/osbuild/image-builder-cli@sha256:9dc78be72c51ab332f6cc9407246de3b7cbcc09f90ac4782a38c5a0a7ce72e60 # pragma: allowlist secret

mkdir -p -- "$output"
output=$(realpath -- "$output")
staging=$(mktemp -d -- "$output/.build.XXXXXXXX")
trap 'sudo rm -rf -- "$staging"' EXIT

sudo podman run \
    --rm \
    --privileged \
    --security-opt label=type:unconfined_t \
    --volume /var/lib/containers/storage:/var/lib/containers/storage \
    --volume "$blueprint:/blueprint.toml:ro" \
    --volume "$staging:/output" \
    "$builder" build \
    --blueprint /blueprint.toml \
    --bootc-ref "$image" \
    --bootc-default-fs btrfs \
    --output-dir /output \
    --output-name disk \
    qcow2

artifact="$staging/disk.qcow2"
if [[ ! -s "$artifact" ]]; then
    printf 'Image Builder did not produce %s\n' "$artifact" >&2
    exit 1
fi
sudo chown -- "$(id -u):$(id -g)" "$artifact"
mv -fT -- "$artifact" "$output/disk.qcow2"
