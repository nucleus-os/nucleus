#!/usr/bin/env bash
# Installs the official swift.org x86_64 toolchain Nucleus pins, the one SDK
# consumers build with on Linux, into a prefix, and verifies it against the
# pinned SHA-256. The pin lives in swift-sdk/toolchain-inputs.json, which this
# reads from a checkout or a URL. The prefix records the verified SHA-256 in
# swift-toolchain.sha256, which Collider compares with the checkout's pin
# before it builds with the toolchain.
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
printf '%s\n' "$sha256" > "$prefix/swift-toolchain.sha256"
"$prefix/usr/bin/swift" --version
