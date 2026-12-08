#!/usr/bin/env bash
# Installs the pinned Bun at ~/.local/bin/bun unless that version is already
# there. The React Native workspace's install, code generation and checks
# run under it on both build roles.
set -euo pipefail

version=1.4.5
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    asset=bun-darwin-aarch64
    sha256=b5d6bc2e13caf14e57c89661e89efd073ff16165b41bfe43882616410609cd10 ;;
  Linux-x86_64)
    asset=bun-linux-x64
    sha256=94559b3b528995a49452f9f2404cec74f2efd7d06e0a000a8cd214b02c3666eb ;;
  *)
    echo "error: no pinned Bun for $(uname -s) $(uname -m)" >&2
    exit 1 ;;
esac

bin_dir="${XDG_BIN_HOME:-$HOME/.local/bin}"
if [[ "$("$bin_dir/bun" --version 2>/dev/null)" == "$version" ]]; then
  exit 0
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl --fail --silent --show-error --location --output "$work/bun.zip" \
  "https://github.com/oven-sh/bun/releases/download/bun-v$version/$asset.zip"
if [[ "$(uname -s)" == Darwin ]]; then
  echo "$sha256  $work/bun.zip" | shasum -a 256 --check --quiet
else
  echo "$sha256  $work/bun.zip" | sha256sum --check --quiet
fi
unzip -q "$work/bun.zip" -d "$work"
mkdir -p "$bin_dir"
install -m 0755 "$work/$asset/bun" "$bin_dir/bun"
echo "install-bun: installed Bun $version at $bin_dir/bun" >&2
