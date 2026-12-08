#!/usr/bin/env bash
# Shared host environment for Nucleus build entry points. Source this file.


case "$(uname -s)/$(uname -m)" in
  Darwin/arm64 | Linux/x86_64) ;;
  *)
    echo "error: Collider runs on the macos-arm64 and linux-x86_64 build roles; this host is $(uname -s)/$(uname -m)" >&2
    return 69 2>/dev/null || exit 69
    ;;
esac

nucleus_toolchain=""
if [[ "$(uname -s)" == Darwin ]]; then
  nucleus_swiftc="$(xcrun --find swiftc 2>/dev/null)" || {
    echo "error: full Xcode 27 with Swift 6.4 must be selected" >&2
    return 127 2>/dev/null || exit 127
  }
  nucleus_swift_version="Apple Swift version 6.4"
else
  # swift.org's pinned toolchain, which collider-setup.sh installs at the one
  # path Linux tasks name on every machine.
  nucleus_swiftc=/opt/swift/usr/bin/swiftc
  if [[ ! -x "$nucleus_swiftc" ]]; then
    echo "error: /opt/swift is not installed; run collider-setup.sh" >&2
    return 127 2>/dev/null || exit 127
  fi
  nucleus_swift_version="Swift version 6.4"
fi
# Read the whole version first: `grep -q` exits at its match, and under a
# caller's pipefail the compiler's resulting SIGPIPE fails the check.
nucleus_swift_banner="$("$nucleus_swiftc" --version 2>/dev/null)" || true
if [[ "$nucleus_swift_banner" != *"$nucleus_swift_version"* ]]; then
  echo "error: $nucleus_swiftc does not provide Swift 6.4" >&2
  return 127 2>/dev/null || exit 127
fi
unset nucleus_swift_version nucleus_swift_banner
nucleus_toolchain="$(cd "$(dirname "$nucleus_swiftc")/.." && pwd)"

export SWIFT_TOOLCHAIN="$nucleus_toolchain"
export SWIFT="$nucleus_toolchain/bin/swift"
export SWIFTC="$nucleus_toolchain/bin/swiftc"
# Host tools that tasks name rather than pin — bun among them — are resolved
# through PATH, so the PATH has to be a property of this contract rather than of
# whichever shell invoked the build. The interactive developer inherits a login
# shell's PATH; a CI runner may start with a minimal one, and would otherwise
# fail to find tools the same repository builds with everywhere else.
for nucleus_tool_prefix in /opt/homebrew/bin /usr/local/bin; do
  if [[ -d "$nucleus_tool_prefix" && ":$PATH:" != *":$nucleus_tool_prefix:"* ]]; then
    export PATH="$PATH:$nucleus_tool_prefix"
  fi
done
export PATH="$nucleus_toolchain/bin:$PATH"
: "${SWIFT_BACKTRACE:=enable=yes,interactive=no}"
export SWIFT_BACKTRACE

unset nucleus_tool_prefix
unset nucleus_fnm_environment
unset nucleus_generator_source_id nucleus_toolchain nucleus_swiftc
