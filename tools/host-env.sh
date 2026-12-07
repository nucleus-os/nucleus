#!/usr/bin/env bash
# Shared host environment for Nucleus build entry points. Source this file.

if [[ -n "${ZSH_VERSION:-}" ]]; then
  # zsh's own expansion for the sourced file's path; only zsh reaches it.
  # shellcheck disable=SC2296
  nucleus_host_env_source="${(%):-%x}"
else
  nucleus_host_env_source="${BASH_SOURCE[0]}"
fi
nucleus_workspace_root="$(cd "$(dirname "$nucleus_host_env_source")/.." && pwd)"

case "$(uname -s)/$(uname -m)" in
  Darwin/arm64 | Linux/x86_64) ;;
  *)
    echo "error: Collider runs on the macos-arm64 and linux-x86_64 build roles; this host is $(uname -s)/$(uname -m)" >&2
    return 69 2>/dev/null || exit 69
    ;;
esac

source "$nucleus_workspace_root/tools/host-platform-env.sh"

nucleus_toolchain=""
nucleus_source_index="$(
  git -C "$nucleus_workspace_root" ls-files --stage -- swift-sdk/source \
    | awk '$1 == "160000" {
        sub(/^swift-sdk\/source\//, "", $4)
        print $1, $2, $4
      }'
)"
if [[ -z "$nucleus_source_index" ]]; then
  echo "error: the Swift source gitlink graph is missing" >&2
  return 127 2>/dev/null || exit 127
fi
if command -v sha256sum >/dev/null 2>&1; then
  nucleus_source_digest="$(printf '%s\n' "$nucleus_source_index" | sha256sum)"
else
  nucleus_source_digest="$(printf '%s\n' "$nucleus_source_index" | shasum -a 256)"
fi
nucleus_source_id="${nucleus_source_digest%% *}"
nucleus_source_id="${nucleus_source_id:0:24}"
export NUCLEUS_SWIFT_SOURCE_ID="$nucleus_source_id"
if [[ "$(uname -s)" == Darwin ]]; then
  nucleus_swiftc="$(xcrun --find swiftc 2>/dev/null)" || {
    echo "error: full Xcode 27 with Swift 6.4 must be selected" >&2
    return 127 2>/dev/null || exit 127
  }
  nucleus_swift_version="Apple Swift version 6.4"
else
  # The host's Swift: a hosted runner's image provides one, and
  # collider-setup.sh installs swift.org's into this prefix where the host has
  # none.
  nucleus_swift_prefix="${XDG_DATA_HOME:-$HOME/.local/share}/nucleus/swift"
  if [[ -x "$nucleus_swift_prefix/usr/bin/swiftc" ]]; then
    nucleus_swiftc="$nucleus_swift_prefix/usr/bin/swiftc"
  else
    nucleus_swiftc="$(command -v swiftc 2>/dev/null)" || {
      echo "error: Swift 6.4 is not installed; collider-setup.sh installs it" >&2
      return 127 2>/dev/null || exit 127
    }
    nucleus_swiftc="$(readlink -f "$nucleus_swiftc")"
  fi
  nucleus_swift_version="Swift version 6.4"
  unset nucleus_swift_prefix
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
# shell's PATH; the builder and the Actions runner are started by launchd with a
# minimal one, and would otherwise fail to find tools the same repository builds
# with everywhere else.
for nucleus_tool_prefix in /opt/homebrew/bin /usr/local/bin; do
  if [[ -d "$nucleus_tool_prefix" && ":$PATH:" != *":$nucleus_tool_prefix:"* ]]; then
    export PATH="$PATH:$nucleus_tool_prefix"
  fi
done
export PATH="$nucleus_toolchain/bin:$PATH"
: "${SWIFT_BACKTRACE:=enable=no}"
export SWIFT_BACKTRACE
: "${NUCLEUS_NATIVE_SDK_ROOT:=${XDG_CACHE_HOME:-$HOME/.cache}/nucleus/nucleus-native-sdk/linux-$(uname -m | sed 's/aarch64/arm64/; s/amd64/x86_64/')}"
export NUCLEUS_NATIVE_SDK_ROOT

unset nucleus_tool_prefix
unset nucleus_host_env_source nucleus_workspace_root
unset nucleus_fnm_environment nucleus_source_index nucleus_source_digest
unset nucleus_generator_source_id nucleus_toolchain nucleus_swiftc nucleus_source_id
