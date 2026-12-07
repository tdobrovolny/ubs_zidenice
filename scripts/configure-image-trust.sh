#!/usr/bin/env bash
set -euo pipefail

if (( $# > 1 )); then
    printf 'Usage: %s [containers-config-directory]\n' "${0##*/}" >&2
    exit 2
fi

script_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
config_dir=${1:-/etc/containers}
repository=ghcr.io/tdobrovolny/ubs_zidenice
policy="$config_dir/policy.json"
backup="$config_dir/policy.json.before-zidenice"
registries_dir="$config_dir/registries.d"
registry_config="$registries_dir/zidenice-signatures.yaml"

if [[ ! -f "$policy" ]]; then
    printf 'Existing container policy not found: %s\n' "$policy" >&2
    exit 1
fi
if [[ -e "$registry_config" ]] && ! cmp -s -- "$registry_config" "$script_dir/zidenice-signatures.yaml"; then
    printf 'Review the existing registry configuration before continuing: %s\n' "$registry_config" >&2
    exit 1
fi

staging=$(mktemp -d -- "$config_dir/.zidenice-trust.XXXXXXXX")
trap 'rm -rf -- "$staging"' EXIT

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
install -m 0644 -- "$script_dir/zidenice-signatures.yaml" "$staging/zidenice-signatures.yaml"
mv -fT -- "$staging/zidenice-signatures.yaml" "$registry_config"
mv -fT -- "$staging/policy.json" "$policy"

if [[ "$config_dir" == /etc/containers ]] && command -v restorecon >/dev/null; then
    restorecon -- "$policy" "$registry_config"
fi
