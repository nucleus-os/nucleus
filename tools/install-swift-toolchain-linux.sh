#!/usr/bin/env bash
# Installs the official swift.org x86_64 toolchain Nucleus pins, the one CI
# builds and SDK consumers build with on Linux, into a prefix, and verifies it
# against the pinned SHA-256. The pin lives in
# collider/toolchain/toolchain-inputs.json, which this reads from a checkout
# or a URL. Collider identifies the toolchain by its release, so a developer's
# swiftly install of that release builds under the same keys.
#
# Usage: tools/install-swift-toolchain-linux.sh <toolchain-inputs.json path or URL> <prefix>
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: tools/install-swift-toolchain-linux.sh <inputs path or URL> <prefix>" >&2
  exit 2
fi
inputs="$1"
prefix="$2"
if [[ "$(uname -m)" != x86_64 ]]; then
  echo "Nucleus supports Linux on x86_64 only; this host is $(uname -m)" >&2
  exit 2
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if [[ "$inputs" == https://* ]]; then
  curl --fail --silent --show-error --location "$inputs" --output "$work/inputs.json"
else
  cp "$inputs" "$work/inputs.json"
fi
read -r url sha256 < <(python3 -I - "$work/inputs.json" <<'EOF'
import json, sys
toolchain = json.load(open(sys.argv[1]))["linuxToolchain"]
print(toolchain["url"], toolchain["sha256"])
EOF
)

echo "installing $url"
curl --fail --silent --show-error --location "$url" --output "$work/swift.tar.gz"
echo "$sha256  $work/swift.tar.gz" | sha256sum --check --quiet
mkdir -p "$prefix"
tar --extract --gzip --file "$work/swift.tar.gz" --directory "$prefix" --strip-components 1
"$prefix/usr/bin/swift" --version
