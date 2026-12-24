export image_name := env("IMAGE_NAME", "ubs_zidenice")
export default_tag := env("DEFAULT_TAG", "latest")
minimal_base := "ghcr.io/ublue-os/ucore-minimal:stable"

alias build-vm := build-qcow2
alias rebuild-vm := rebuild-qcow2
alias run-vm := run-vm-qcow2

[private]
default:
    @just --list

# Check Just Syntax
[group('Just')]
[positional-arguments]
check *files:
    #!/usr/bin/bash
    set -euo pipefail
    if (( $# == 0 )); then
        find . -type f -name "*.just" -exec just -- check {} +
        set -- Justfile
    fi
    for file in "$@"; do
        echo "Checking syntax: $file"
        just --unstable --fmt --check -f "$file"
    done

# Fix Just Syntax
[group('Just')]
fix:
    #!/usr/bin/bash
    set -euo pipefail
    find . -type f -name "*.just" -print0 | while IFS= read -r -d '' file; do
        echo "Formatting: $file"
        just --unstable --fmt -f "$file"
    done
    echo "Formatting: Justfile"
    just --unstable --fmt -f Justfile

# Clean Repo
[group('Utility')]
clean:
    #!/usr/bin/bash
    set -eoux pipefail
    touch _build
    find *_build* -exec rm -rf {} \;
    rm -f previous.manifest.json
    rm -f changelog.md
    rm -f output.env
    rm -rf output/

# Sudo Clean Repo
[group('Utility')]
[private]
sudo-clean:
    just sudoif just clean

# sudoif bash function
[group('Utility')]
[private]
sudoif command *args:
    #!/usr/bin/bash
    function sudoif(){
        if [[ "${UID}" -eq 0 ]]; then
            "$@"
        elif [[ "$(command -v sudo)" && -n "${SSH_ASKPASS:-}" ]] && [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]]; then
            /usr/bin/sudo --askpass "$@" || exit 1
        elif [[ "$(command -v sudo)" ]]; then
            /usr/bin/sudo "$@" || exit 1
        else
            exit 1
        fi
    }
    sudoif {{ command }} {{ args }}

# Build the selected image, with an optional base image override
build $target_image=image_name $tag=default_tag $base_image="":
    #!/usr/bin/env bash

    build_timestamp="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    BUILD_ARGS=(--build-arg "BUILD_TIMESTAMP=${build_timestamp}")
    if [[ -z "$base_image" && "$tag" == minimal ]]; then
        base_image="{{ minimal_base }}"
    fi
    if [[ -n "$base_image" ]]; then
        BUILD_ARGS+=(--build-arg "BASE_IMAGE=$base_image")
    fi
    if [[ -z "$(git status -s)" ]]; then
        BUILD_ARGS+=("--build-arg" "SHA_HEAD_SHORT=$(git rev-parse --short HEAD)")
    fi

    podman build \
        "${BUILD_ARGS[@]}" \
        --pull=newer \
        --tag "${target_image}:${tag}" \
        .

# Build the uCore Minimal image
build-minimal target_image=image_name tag="minimal": (build target_image tag minimal_base)

# Make the requested image available in rootful Podman storage.
_rootful_load_image $target_image=image_name $tag=default_tag:
    #!/usr/bin/bash
    set -euo pipefail

    image="${target_image}:${tag}"
    if [[ "$UID" != 0 ]] && user_image_id=$(podman image inspect --format '{{ '{{.Id}}' }}' "$image" 2>/dev/null); then
        root_image_id=$(just sudoif podman image inspect --format '{{ '{{.Id}}' }}' "$image" || true)
        if [[ "$user_image_id" != "$root_image_id" ]]; then
            podman save "$image" | just sudoif podman load
        fi
    elif [[ "$image" != localhost/* ]] || ! just sudoif podman image exists "$image"; then
        just sudoif podman pull "$image"
    fi

# Build a QCOW2 virtual machine image
[group('Build Virtal Machine Image')]
build-qcow2 target_image=("localhost/" + image_name) tag=default_tag: (_build-disk target_image tag "qcow2")

# Build a RAW virtual machine image
[group('Build Virtal Machine Image')]
build-raw target_image=("localhost/" + image_name) tag=default_tag: (_build-disk target_image tag "raw")

# Build an ISO virtual machine image
[group('Build Virtal Machine Image')]
build-iso target_image=("localhost/" + image_name) tag=default_tag: (_build-disk target_image tag "iso")

_disk-path tag $type:
    #!/usr/bin/env bash
    root="{{ if tag == 'minimal' { 'output/minimal' } else { 'output' } }}"
    root_fs=${ROOT_FS:-xfs}
    if [[ $type != iso && $root_fs != xfs && $root_fs != btrfs ]]; then
        printf 'Unsupported ROOT_FS: %s (expected xfs or btrfs)\n' "$root_fs" >&2
        exit 2
    fi
    case "$type" in
        qcow2) printf '%s/qcow2/disk-%s.qcow2\n' "$root" "$root_fs" ;;
        raw) printf '%s/image/disk-%s.raw\n' "$root" "$root_fs" ;;
        iso) printf '%s/bootiso/install.iso\n' "$root" ;;
        *) echo "Expected disk type qcow2, raw, or iso." >&2; exit 2 ;;
    esac

_build-disk $target_image $tag $type: (_rootful_load_image target_image tag)
    #!/usr/bin/env bash
    set -euo pipefail
    image_file=$(just _disk-path "$tag" "$type")
    output=$(dirname -- "$image_file")
    if [[ "$type" == iso ]]; then
        type=anaconda-iso
        output=$(dirname -- "$output")
    fi
    bash scripts/build-disk.sh "$type" "$target_image:$tag" "$output"

# Rebuild a QCOW2 virtual machine image
[group('Build Virtal Machine Image')]
rebuild-qcow2 $target_image=("localhost/" + image_name) $tag=default_tag: (build target_image tag) && (build-qcow2 target_image tag)

# Rebuild a RAW virtual machine image
[group('Build Virtal Machine Image')]
rebuild-raw $target_image=("localhost/" + image_name) $tag=default_tag: (build target_image tag) && (build-raw target_image tag)

# Rebuild an ISO virtual machine image
[group('Build Virtal Machine Image')]
rebuild-iso $target_image=("localhost/" + image_name) $tag=default_tag: (build target_image tag) && (build-iso target_image tag)

# Run a virtual machine with the specified image type and configuration
_run-vm $target_image $tag $type:
    #!/usr/bin/bash
    set -eoux pipefail

    image_file=$(just _disk-path "$tag" "$type")

    # Build the image if it does not exist
    if [[ ! -f "${image_file}" ]]; then
        just "build-${type}" "$target_image" "$tag"
    fi

    # Determine an available port to use
    port=8006
    while grep -q :${port} <<< $(ss -tunalp); do
        port=$(( port + 1 ))
    done
    echo "Using Port: ${port}"
    echo "Connect to http://localhost:${port}"

    # Set up the arguments for running the VM
    run_args=()
    run_args+=(--rm --privileged)
    run_args+=(--pull=newer)
    run_args+=(--publish "127.0.0.1:${port}:8006")
    run_args+=(--env "CPU_CORES=4")
    run_args+=(--env "RAM_SIZE=8G")
    run_args+=(--env "DISK_SIZE=64G")
    run_args+=(--env "TPM=Y")
    run_args+=(--env "GPU=Y")
    run_args+=(--device=/dev/kvm)
    run_args+=(--volume "${PWD}/${image_file}":"/boot.${type}")
    run_args+=(docker.io/qemux/qemu)

    # Run the VM and open the browser to connect
    (sleep 30 && xdg-open http://localhost:"$port") &
    podman run "${run_args[@]}"

# Run a virtual machine from a QCOW2 image
[group('Run Virtal Machine')]
run-vm-qcow2 $target_image=("localhost/" + image_name) $tag=default_tag: && (_run-vm target_image tag "qcow2")

# Run a virtual machine from a RAW image
[group('Run Virtal Machine')]
run-vm-raw $target_image=("localhost/" + image_name) $tag=default_tag: && (_run-vm target_image tag "raw")

# Run a virtual machine from an ISO
[group('Run Virtal Machine')]
run-vm-iso $target_image=("localhost/" + image_name) $tag=default_tag: && (_run-vm target_image tag "iso")

# Run a virtual machine using systemd-vmspawn
[group('Run Virtal Machine')]
spawn-vm $rebuild="0" $type="qcow2" $ram="6G" $target_image=("localhost/" + image_name) $tag=default_tag:
    #!/usr/bin/env bash

    set -euo pipefail

    image_file=$(just _disk-path "$tag" "$type")
    if [[ "$rebuild" == 1 ]]; then
        just "build-$type" "$target_image" "$tag"
    fi

    systemd-vmspawn \
      -M "bootc-image" \
      --console=gui \
      --cpus=2 \
      --ram="$(/usr/bin/numfmt --from=iec "$ram")" \
      --network-user-mode \
      --vsock=false --pass-ssh-key=false \
      -i "$image_file"

# Runs shell check on all Bash scripts
lint:
    #!/usr/bin/env bash
    set -eoux pipefail
    # Check if shellcheck is installed
    if ! command -v shellcheck &> /dev/null; then
        echo "shellcheck could not be found. Please install it."
        exit 1
    fi
    # Run shellcheck on all Bash scripts
    /usr/bin/find . -iname "*.sh" -type f -exec shellcheck "{}" +

# Runs shfmt on all Bash scripts
format:
    #!/usr/bin/env bash
    set -eoux pipefail
    # Check if shfmt is installed
    if ! command -v shfmt &> /dev/null; then
        echo "shfmt could not be found. Please install it."
        exit 1
    fi
    # Run shfmt on all Bash scripts
    /usr/bin/find . -iname "*.sh" -type f -exec shfmt --write "{}" ';'
