#!/usr/bin/env bash
# Renovate reads ASF versions from GitHub releases, which writes the git tag's
# commit SHA as the digest. Write the image digest for the new tag back.
set -euo pipefail

file="$1"
tag="$2"
repo="justarchinet/archisteamfarm"

token="$(curl -fsSL "https://ghcr.io/token?scope=repository:${repo}:pull" | jq -r .token)"
digest="$(curl -fsSI \
  -H "Authorization: Bearer ${token}" \
  -H "Accept: application/vnd.oci.image.index.v1+json" \
  -H "Accept: application/vnd.docker.distribution.manifest.list.v2+json" \
  -H "Accept: application/vnd.oci.image.manifest.v1+json" \
  -H "Accept: application/vnd.docker.distribution.manifest.v2+json" \
  "https://ghcr.io/v2/${repo}/manifests/${tag}" |
  tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" { print $2 }')"

if [[ ! "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
  echo "no image digest for ${repo}:${tag}" >&2
  exit 1
fi

sed -i -E "s|^([[:space:]]*tag: )${tag//./\\.}(@[^[:space:]]+)?\$|\1${tag}@${digest}|" "${file}"
grep -q "tag: ${tag}@${digest}\$" "${file}"
