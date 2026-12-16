#!/usr/bin/env bash
# Prints the latest upstream Azure Linux 3 base disk image version on stdout.
#
# Microsoft publishes the Azure Linux VHDX base images as OCI artifacts on
# MCR (Microsoft Container Registry), not as plain files:
#   3.0: mcr.microsoft.com/azurelinux/3.0/image/minimal-os:<tag>
#   4.0: mcr.microsoft.com/azurelinux/catalog/minimal-os:4-<YYYYMMDDNN>
# (see microsoft/azure-linux-image-tools#954). We list the repository tags
# through the anonymous OCI distribution API and keep the highest
# `3.0.<YYYYMMDD>` tag (no -rc, -preview or per-arch suffix), which becomes
# VERSION as is (e.g. 3.0.20261207).
#
# Runs in the upstream-watch reusable workflow (no KVM needed): keep
# it portable bash + curl + jq only.

set -euo pipefail

REPO='azurelinux/3.0/image/minimal-os'
URL="https://mcr.microsoft.com/v2/${REPO}/tags/list"

json=$(curl -fsSL --retry 3 "$URL")
latest=$(printf '%s' "$json" \
  | jq -r '.tags[]' \
  | grep -E '^3\.0\.[0-9]{8}$' \
  | sort -V \
  | tail -n1)

if [[ -z "$latest" ]]; then
  echo "::error::no 3.0.<YYYYMMDD> tag found in $URL, upstream may have changed the layout" >&2
  exit 1
fi

printf '%s\n' "$latest"
