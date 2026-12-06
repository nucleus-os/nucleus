#!/usr/bin/env bash
# Builds every sample in nucleus-os/samples against one published nucleus-sdk
# version, the way a new clone would: fresh SwiftPM state, each sample's own
# manifest, and its nucleus-sdk dependency resolved at that version. A sample
# with tests runs them. Protected-main CI runs this after each publication;
# run it locally to check the samples against any published version. The
# samples' committed pins are left alone: moving them is a samples commit.
#
# Usage: tools/check-samples.sh <version>
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: tools/check-samples.sh <version>" >&2
  exit 2
fi
version="$1"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

git clone --quiet --depth 1 https://github.com/nucleus-os/samples "$work/samples"
echo "samples at $(git -C "$work/samples" rev-parse HEAD), nucleus-sdk $version"

state="$work/swiftpm"
failed=()
for manifest in "$work"/samples/*/Package.swift; do
  sample="$(dirname "$manifest")"
  name="$(basename "$sample")"
  echo "== $name"
  swiftpm=(
    --package-path "$sample" --scratch-path "$work/build/$name"
    --cache-path "$state/cache" --config-path "$state/config"
    --security-path "$state/security"
  )
  if swift package "${swiftpm[@]}" resolve &&
    swift package "${swiftpm[@]}" resolve nucleus-sdk --version "$version" &&
    swift build "${swiftpm[@]}" &&
    { [[ ! -d $sample/Tests ]] || swift test "${swiftpm[@]}"; }; then
    echo "$name: ok"
  else
    failed+=("$name")
  fi
done

if [[ ${#failed[@]} -gt 0 ]]; then
  echo "samples failed against nucleus-sdk $version: ${failed[*]}" >&2
  exit 1
fi
echo "every sample builds against nucleus-sdk $version"
