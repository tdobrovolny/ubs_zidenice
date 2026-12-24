#!/usr/bin/env bash
set -euo pipefail

if (( $# != 3 )) || [[ $1 != qcow2 && $1 != raw && $1 != anaconda-iso ]]; then
    printf 'Usage: %s <qcow2|raw|anaconda-iso> <image-in-rootful-podman-storage> <output-directory>\n' "${0##*/}" >&2
    exit 2
fi

format=$1
image=$2
output=$3
root_fs=${ROOT_FS:-xfs}
if [[ $format != anaconda-iso && $root_fs != xfs && $root_fs != btrfs ]]; then
    printf 'Unsupported ROOT_FS: %s (expected xfs or btrfs)\n' "$root_fs" >&2
    exit 2
fi
script_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
builder=ghcr.io/osbuild/image-builder-cli@sha256:9dc78be72c51ab332f6cc9407246de3b7cbcc09f90ac4782a38c5a0a7ce72e60 # pragma: allowlist secret

mkdir -p -- "$output"
output=$(realpath -- "$output")
staging=$(mktemp -d -- "$output/.build.XXXXXXXX")
trap 'sudo rm -rf -- "$staging"' EXIT

podman_args=(
    --rm --privileged
    --security-opt label=type:unconfined_t
    --volume /var/lib/containers/storage:/var/lib/containers/storage
    --volume "$staging:/output"
)

if [[ $format == anaconda-iso ]]; then
    podman_args+=(--net=host --volume "$script_dir/../disk_config/iso.toml:/config.toml:ro")
    if [[ -n ${BIB_IMAGE:-} ]]; then
        podman_args+=(--pull=newer "$BIB_IMAGE")
        use_librepo=true
    else
        # Use the Bootc Image Builder entry point with Fedora's RPM tools.
        podman_args+=(--volume /store --volume /rpmmd --entrypoint /bin/bash "$builder" -ec '
            ln /usr/bin/image-builder /usr/bin/bootc-image-builder
            exec /usr/bin/bootc-image-builder "$@"
        ' --)
        # The Fedora builder's librepo source stalled on installer RPM downloads.
        use_librepo=false
    fi
    sudo podman run "${podman_args[@]}" \
        --type anaconda-iso --use-librepo="$use_librepo" --rootfs=btrfs \
        --output /output --chown "$(id -u):$(id -g)" "$image"
    artifact=bootiso/install.iso
else
    ignition_platform=${IGNITION_PLATFORM:-qemu}
    case "$ignition_platform" in
        qemu|metal) ;;
        *) printf 'Unsupported Ignition platform: %s\n' "$ignition_platform" >&2; exit 2 ;;
    esac
    kernel_args="ignition.platform.id=$ignition_platform"
    layout_args=()
    if [[ $root_fs == btrfs ]]; then
        layout_args=(--bootc-variant btrfs)
        # CoreOS' default first-boot mount targets the top-level filesystem.
        kernel_args+=' root=LABEL=root rootflags=subvol=root'
    fi
    blueprint="$staging/blueprint.toml"
    sed "s/ignition.platform.id=qemu/$kernel_args/" \
        "$script_dir/../disk_config/disk.toml" > "$blueprint"
    # This builder warns about the filesystem minimum even though it applies it
    # to the source image's partition table.
    sudo podman run "${podman_args[@]}" \
        --volume "$blueprint:/blueprint.toml:ro" \
        "$builder" build --blueprint /blueprint.toml --ignore-warnings \
        --bootc-ref "$image" "${layout_args[@]}" \
        --output-dir /output --output-name disk "$format"
    artifact="disk.$format"
fi
if [[ ! -s "$staging/$artifact" ]]; then
    printf 'Image Builder did not produce %s\n' "$artifact" >&2
    exit 1
fi
mkdir -p -- "$(dirname -- "$output/$artifact")"
sudo chown -- "$(id -u):$(id -g)" "$staging/$artifact"
mv -fT -- "$staging/$artifact" "$output/$artifact"
if [[ $format == anaconda-iso && -f "$staging/manifest-anaconda-iso.json" ]]; then
    mv -fT -- "$staging/manifest-anaconda-iso.json" "$output/manifest-anaconda-iso.json"
fi
