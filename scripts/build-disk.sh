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

# Let CoreOS mount the Btrfs root during Ignition, then record the boot
# arguments for subsequent boots using its regular first-boot services.
set_btrfs_default_subvolume() (
    mount_dir=$(mktemp -d)
    loop_device=
    # shellcheck disable=SC2329 # Invoked by the exit trap in this subshell.
    cleanup_mount() {
        if mountpoint -q "$mount_dir"; then
            sudo umount "$mount_dir" || return
        fi
        if [[ -n "$loop_device" ]]; then
            sudo losetup --detach "$loop_device" || return
        fi
        rmdir -- "$mount_dir"
    }
    trap 'cleanup_mount || exit 1' EXIT

    loop_device=$(sudo losetup --find --show --partscan "$1")
    sudo udevadm settle
    root_partition=$(lsblk --noheadings --paths --raw --output NAME,PARTLABEL "$loop_device" |
        awk '$2 == "root" { print $1 }')
    sudo mount -t btrfs -o subvolid=5 "$root_partition" "$mount_dir"
    sudo btrfs subvolume set-default "$mount_dir/root"
)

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
    layout_args=()
    build_format=$format
    if [[ $root_fs == btrfs ]]; then
        layout_args=(--bootc-variant btrfs)
        # Prepare the default subvolume on the RAW disk before QCOW2 conversion.
        build_format=raw
    fi
    blueprint="$staging/blueprint.toml"
    sed "s/ignition.platform.id=qemu/ignition.platform.id=$ignition_platform/" \
        "$script_dir/../disk_config/disk.toml" > "$blueprint"
    # This builder warns about the filesystem minimum even though it applies it
    # to the source image's partition table.
    sudo podman run "${podman_args[@]}" \
        --volume "$blueprint:/blueprint.toml:ro" \
        "$builder" build --blueprint /blueprint.toml --ignore-warnings \
        --bootc-ref "$image" "${layout_args[@]}" \
        --output-dir /output --output-name disk "$build_format"
    if [[ $root_fs == btrfs ]]; then
        set_btrfs_default_subvolume "$staging/disk.raw"
        if [[ $format == qcow2 ]]; then
            sudo qemu-img convert -c -f raw -O qcow2 "$staging/disk.raw" "$staging/disk.qcow2"
        fi
    fi
    artifact="disk.$format"
fi
if [[ ! -s "$staging/$artifact" ]]; then
    printf 'Image Builder did not produce %s\n' "$artifact" >&2
    exit 1
fi
destination="$output/$artifact"
if [[ $format != anaconda-iso ]]; then
    destination="$output/disk-$root_fs.$format"
fi
mkdir -p -- "$(dirname -- "$destination")"
sudo chown -- "$(id -u):$(id -g)" "$staging/$artifact"
mv -fT -- "$staging/$artifact" "$destination"
if [[ $format == anaconda-iso && -f "$staging/manifest-anaconda-iso.json" ]]; then
    mv -fT -- "$staging/manifest-anaconda-iso.json" "$output/manifest-anaconda-iso.json"
fi
