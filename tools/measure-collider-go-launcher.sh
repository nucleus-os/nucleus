#!/usr/bin/env bash
# Measure the launcher with the full command and dependency graph linked.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
checkout="$(mktemp -d)"
trap 'rm -rf "$checkout"' EXIT
mkdir -p "$checkout/tools" "$checkout/collider"
cp "$root/tools/collider-go-launcher.sh" "$root/tools/install-collider-go.sh" "$checkout/tools/"
cp "$root/collider/go.mod" "$root/collider/go.sum" "$checkout/collider/"
cp -R "$root/collider/cmd" "$root/collider/internal" "$checkout/collider/"
launcher="$checkout/tools/collider-go-launcher.sh"
cd "$checkout/collider/cmd"

echo "Toolchain selection and module acquisition (existing account module cache)"
/usr/bin/time -p bash -c '"$1" --go-tool version && "$1" --go-tool mod download' _ "$launcher"

export GOCACHE="$checkout/build-cache"
echo "Cold compiler cache"
/usr/bin/time -p "$launcher" status
echo "Warm launcher (three trials)"
for attempt in 1 2 3; do
  echo "Trial $attempt"
  /usr/bin/time -p "$launcher" status
done

# Change an observable string so the last call must execute the edited code.
sed 's/Show the current workspace/Show the measured workspace/' collider/main.go > collider/main.go.new
mv collider/main.go.new collider/main.go
echo "First launcher call after a one-file edit"
/usr/bin/time -p "$launcher" status --help
