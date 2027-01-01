#!/usr/bin/env bash
set -euo pipefail

# Overlap acquisition with the Go build and the Visual Studio
# survey. Publish only a complete download on the same volume.
# Setup verifies the pin and owns installation even on a miss.
prefetch_swift() (
  pins=collider/toolchain/toolchain-inputs.json
  url=$(jq -ber '.windowsToolchain.url' "$pins")
  digest=$(jq -ber '.windowsToolchain.sha256' "$pins")
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || exit 1
  downloads="$(cygpath -u "$LOCALAPPDATA")/bitmeadow/collider/downloads"
  mkdir -p "$downloads"
  [[ ! -f "$downloads/$digest" ]] || exit 0
  archive=$(mktemp "$downloads/../.swift.XXXXXXXX")
  trap 'rm -f "$archive"' EXIT
  curl --fail --silent --show-error --location --proto '=https' --max-time 120 --output "$archive" "$url"
  # If setup has reached this entry it owns the download already.
  [[ ! -e "$downloads/$digest.lock" ]] || exit 0
  ln "$archive" "$downloads/$digest"
  echo 'Staged the Swift download for verification by Collider.'
)
prefetch_swift &
download=$!
tools/collider setup --install
wait "$download" || echo 'Setup handled Swift acquisition directly.'
