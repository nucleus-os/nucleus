#!/usr/bin/env bash
# Exercise the Go launcher during the rebuild.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
module="$root/collider"
toolchain="$(awk '$1 == "toolchain" {print $2}' "$module/go.mod")"
if [[ ! "$toolchain" =~ ^go[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "collider: expected an exact Go toolchain in $module/go.mod" >&2
  exit 1
fi

export GOTOOLCHAIN="$toolchain" GOWORK=off
if command -v go >/dev/null; then
  go_command="$(command -v go)"
else
  go_command="$("$root/tools/install-collider-go.sh" "$toolchain")"
fi

if [[ "${1:-}" == "--go-tool" ]]; then
  shift
  exec "$go_command" -C "$module" "$@"
fi

# Go owns the link output and touches it when it is already current. macOS
# rescans an executable after such a change, so the launcher runs a clone that
# it refreshes only when Go replaces the link output's inode. The hard link
# keeps the inode it was cloned from alive, so a reused inode number cannot
# masquerade as the current one.
bin_dir="$root/.nucleus/bin"
bin="$bin_dir/collider-go"
link="$bin_dir/collider-go.link"
mkdir -p "$bin_dir"
GOMAXPROCS="${GOMAXPROCS:-8}" "$go_command" -C "$module" build -mod=readonly -buildvcs=false -p 8 -o "$link" ./cmd/collider
if [[ ! -x "$bin" || ! "$link" -ef "$bin_dir/collider-go.cloned" ]]; then
  cp -c "$link" "$bin.next" 2>/dev/null || cp --reflink=auto "$link" "$bin.next"
  mv -f "$bin.next" "$bin"
  ln -f "$link" "$bin_dir/collider-go.cloned"
fi
export NUCLEUS_WORKSPACE_ROOT="$root"
exec "$bin" "$@"
