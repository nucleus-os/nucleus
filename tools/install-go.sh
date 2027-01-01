#!/usr/bin/env bash
# Install the exact toolchain from a checksummed distribution.
set -euo pipefail

version="${1:?expected a Go version}"
case "$version/$(uname -s)/$(uname -m)" in
  go1.27.5/Darwin/arm64)
    platform=darwin-arm64
    checksum=fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0
    cache="${HOME}/Library/Caches/Bitmeadow/Collider"
    ;;
  go1.27.5/Linux/x86_64)
    platform=linux-amd64
    checksum=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
    cache="${XDG_CACHE_HOME:-${HOME}/.cache}/bitmeadow/collider"
    ;;
  *)
    echo "collider: no Go distribution pinned for $version on this host" >&2
    exit 1
    ;;
esac

parent="$cache/toolchains"
install="$parent/$version-$platform"
if [[ ! -x "$install/bin/go" ]]; then
  mkdir -p "$parent"
  staging="$(mktemp -d "$parent/.go.XXXXXXXX")"
  trap 'rm -rf "$staging"' EXIT
  archive="$staging/go.tar.gz"
  curl --fail --silent --show-error --location --retry 2 \
    "https://go.dev/dl/$version.$platform.tar.gz" -o "$archive"
  (cd "$staging" && printf '%s  go.tar.gz\n' "$checksum" | shasum -a 256 -c - >&2)
  tar -xzf "$archive" -C "$staging"
  # The staging name matches the final directory name for concurrent installs.
  mv "$staging/go" "$staging/$version-$platform"
  mv -n "$staging/$version-$platform" "$parent/"
fi
test -x "$install/bin/go"
printf '%s\n' "$install/bin/go"
