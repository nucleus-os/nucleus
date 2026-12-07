#!/usr/bin/env bash
# Installs the official swift.org toolchain Nucleus pins for this machine's
# architecture, the one SDK consumers build with on Linux, into a prefix, and
# verifies it against the pinned SHA-256. The pins live in
# swift-sdk/target-sdk-inputs.json, which this reads from a checkout or a URL.
#
# Usage: tools/install-swift-toolchain-linux.sh <target-sdk-inputs.json path or URL> <prefix>
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: tools/install-swift-toolchain-linux.sh <inputs path or URL> <prefix>" >&2
  exit 2
fi
inputs="$1"
prefix="$2"
case "$(uname -m)" in
  aarch64 | arm64) architecture=arm64 ;;
  x86_64) architecture=x86_64 ;;
  *) echo "unsupported architecture: $(uname -m)" >&2; exit 2 ;;
esac

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if [[ "$inputs" == https://* ]]; then
  curl --fail --silent --show-error --location "$inputs" --output "$work/inputs.json"
else
  cp "$inputs" "$work/inputs.json"
fi
read -r url sha256 < <(python3 -I - "$work/inputs.json" "$architecture" <<'EOF'
import json, sys
inputs, architecture = sys.argv[1], sys.argv[2]
for target in json.load(open(inputs))["linuxTargets"]:
    if target["architecture"] == architecture:
        toolchain = target["swiftToolchain"]
        print(toolchain["url"], toolchain["sha256"])
        break
else:
    raise SystemExit(f"no Swift toolchain pinned for {architecture}")
EOF
)

echo "installing $url"
curl --fail --silent --show-error --location "$url" --output "$work/swift.tar.gz"
echo "$sha256  $work/swift.tar.gz" | sha256sum --check --quiet
mkdir -p "$prefix"
tar --extract --gzip --file "$work/swift.tar.gz" --directory "$prefix" --strip-components 1
"$prefix/usr/bin/swift" --version
