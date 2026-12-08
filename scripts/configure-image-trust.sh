#!/usr/bin/env bash
set -euo pipefail

if (( $# > 2 )); then
    printf 'Usage: %s [containers-config-directory [image-repository]]\n' "${0##*/}" >&2
    exit 2
fi

script_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
config_dir=${1:-/etc/containers}
repository=${2:-ghcr.io/tdobrovolny/ubs_zidenice}
if [[ ! $repository =~ ^[a-z0-9][a-z0-9.-]*(:[0-9]+)?(/[a-z0-9]+([._-]+[a-z0-9]+)*)+$ ]]; then
    printf 'Expected a registry and repository without a tag or digest: %s\n' "$repository" >&2
    exit 2
fi
policy="$config_dir/policy.json"
backup="$config_dir/policy.json.before-zidenice"
registries_dir="$config_dir/registries.d"
registry_config="$registries_dir/zidenice-signatures.yaml"

if [[ ! -f "$policy" ]]; then
    printf 'Existing container policy not found: %s\n' "$policy" >&2
    exit 1
fi
staging=$(mktemp -d -- "$config_dir/.zidenice-trust.XXXXXXXX")
trap 'rm -rf -- "$staging"' EXIT
printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "$repository" > "$staging/zidenice-signatures.yaml"
if [[ -e "$registry_config" ]] && ! cmp -s -- "$registry_config" "$staging/zidenice-signatures.yaml"; then
    printf 'Review the existing registry configuration before continuing: %s\n' "$registry_config" >&2
    exit 1
fi

# Preserve explicit transport rules and any existing restrictive default.
# A permissive global default is incompatible with bootc's enforced mode.
key_data=$(base64 -w 0 -- "$script_dir/../cosign.pub")
jq -e --arg repository "$repository" --arg key "$key_data" '
    if (.default | type != "array" or length == 0) then
        error("Expected an existing, non-empty default policy")
    else
        .default |= (
            map(select(.type != "insecureAcceptAnything"))
            | if length == 0 then [{"type": "reject"}] else . end
        )
        | .transports.docker[$repository] = [{
            type: "sigstoreSigned",
            keyData: $key,
            signedIdentity: {type: "matchRepository"}
        }]
    end
' "$policy" > "$staging/policy.json"
chmod --reference="$policy" "$staging/policy.json"

if ! cmp -s -- "$policy" "$staging/policy.json" && [[ ! -e "$backup" ]]; then
    cp -a -- "$policy" "$backup"
fi

mkdir -p -- "$registries_dir"
chmod 0644 -- "$staging/zidenice-signatures.yaml"
mv -fT -- "$staging/zidenice-signatures.yaml" "$registry_config"
mv -fT -- "$staging/policy.json" "$policy"

if [[ "$config_dir" == /etc/containers ]] && command -v restorecon >/dev/null; then
    restorecon -- "$policy" "$registry_config"
fi
