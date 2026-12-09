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

bin="$root/.nucleus/bin/collider-go"
mkdir -p "$(dirname "$bin")"
GOMAXPROCS="${GOMAXPROCS:-8}" "$go_command" -C "$module" build -mod=readonly -buildvcs=false -p 8 -o "$bin" ./cmd/collider
export NUCLEUS_WORKSPACE_ROOT="$root"
exec "$bin" "$@"
