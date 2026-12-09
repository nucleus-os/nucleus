#!/usr/bin/env bash
# Nucleus first-run setup and repair. Run this once on a fresh clone:
#
#   ./collider-setup.sh
#
# On macOS it validates Xcode. On Linux it installs the Ubuntu packages the
# linux-x86_64 build role builds from (tools/linux-packages.txt) and swift.org's
# Swift where the host has none. Then it builds the optimized `collider` binary
# and installs the `collider` launcher on your PATH. Re-run it any time to
# repair the tool installation. Workspace readiness and build artifacts belong
# to Collider itself.
set -euo pipefail

case "$(uname -s)/$(uname -m)" in
  Darwin/arm64 | Linux/x86_64) ;;
  *)
    echo "error: Collider runs on the macos-arm64 and linux-x86_64 build roles; this host is $(uname -s)/$(uname -m)" >&2
    exit 69
    ;;
esac

# --without-native-sources leaves the submodules tools/native-source-submodules.txt
# lists uninitialized: a checkout that installs the prebuilt native
# dependencies never reads them, and CI checks out that way.
without_native_sources=0
if [[ "${1:-}" == --without-native-sources ]]; then
  without_native_sources=1
  shift
fi

case "${1:-}" in
  "" | --repair | --force) ;;
  *)
    echo "collider-setup.sh performs first-run setup and repair only." >&2
    echo "After setup, use the installed 'collider' command (e.g. 'collider build')." >&2
    exit 2
    ;;
esac

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export NUCLEUS_WORKSPACE_ROOT="$root"

host_env="$root/tools/host-env.sh"

# Collider builds a complete monorepo checkout. Initialize only absent
# submodules before compiling Collider itself. Existing checkouts are user
# source state and must never be reset to the index by setup/repair.
initialize_missing_submodules() {
  local line submodule_path
  local skipped=()
  if [[ "$without_native_sources" == 1 ]]; then
    while IFS= read -r line; do skipped+=("$line"); done \
      < <(grep -v -e '^#' -e '^$' "$root/tools/native-source-submodules.txt")
  fi
  while IFS= read -r line; do
    [[ "${line:0:1}" == "-" ]] || continue
    line="${line:1}"
    submodule_path="${line#* }"
    submodule_path="${submodule_path%% *}"
    for skip in ${skipped[@]+"${skipped[@]}"}; do
      [[ "$submodule_path" == "$skip" ]] && continue 2
    done
    # An uninitialized submodule's directory still sits inside the
    # superproject's work tree; only its own top level marks a checkout.
    if [[ "$(git -C "$root/$submodule_path" rev-parse --show-toplevel 2>/dev/null)" \
        == "$(cd "$root/$submodule_path" 2>/dev/null && pwd -P)" ]]; then
      continue
    fi
    echo "collider-setup: initializing submodule $submodule_path..." >&2
    git -C "$root" submodule update --init --recursive -- "$submodule_path"
  done < <(git -C "$root" submodule status --recursive)
}
initialize_missing_submodules

# True when the selected Xcode compiler resolves.
toolchain_present() { ( source "$host_env" ) >/dev/null 2>&1; }

# 1. On Linux, install the build role's packages and swift.org's pinned
#    toolchain at /opt/swift: the host's own when it is that release, as on
#    GitHub's ubuntu-26.04 image, and swift.org's download otherwise.
if [[ "$(uname -s)" == Linux ]]; then
  if [[ ! -r /etc/os-release ]] || ! grep -qx 'ID=ubuntu' /etc/os-release; then
    echo "error: the linux-x86_64 build role runs on Ubuntu 26.04 or newer" >&2
    exit 69
  fi
  mapfile -t packages < <(grep -v -e '^#' -e '^$' "$root/tools/linux-packages.txt")
  missing=()
  for package in "${packages[@]}"; do
    status="$(dpkg-query --show --showformat='${db:Status-Status}' "$package" 2>/dev/null)" || true
    [[ "$status" == installed ]] || missing+=("$package")
  done
  if ((${#missing[@]} > 0)); then
    echo "collider-setup: installing ${#missing[@]} Ubuntu packages..." >&2
    sudo apt-get update --quiet
    sudo DEBIAN_FRONTEND=noninteractive apt-get install --yes \
      --no-install-recommends --quiet "${missing[@]}"
  fi
  pinned_release="$(sed -n 's/.*"snapshot": "swift-\([0-9.]*\)-RELEASE".*/\1/p' \
    "$root/swift-sdk/toolchain-inputs.json")"
  # Tasks name the toolchain at one fixed path. A host that already has the
  # pinned release, as GitHub's ubuntu-26.04 image does, is linked there;
  # only a host without it downloads swift.org's.
  if ! grep -q "Swift version $pinned_release " \
      <<<"$(/opt/swift/usr/bin/swift --version 2>/dev/null)"; then
    host_swift="$(command -v swift 2>/dev/null || true)"
    if [[ -n "$host_swift" ]] && grep -q "Swift version $pinned_release " \
        <<<"$("$host_swift" --version 2>/dev/null)"; then
      host_root="$(dirname "$(dirname "$(dirname "$(readlink -f "$host_swift")")")")"
      echo "collider-setup: linking /opt/swift to the host's Swift $pinned_release at $host_root..." >&2
      sudo rm -rf /opt/swift
      sudo ln -sfn "$host_root" /opt/swift
    else
      echo "collider-setup: installing swift.org's Swift $pinned_release at /opt/swift..." >&2
      sudo rm -rf /opt/swift
      sudo "$root/tools/install-swift-toolchain-linux.sh" \
        "$root/swift-sdk/toolchain-inputs.json" /opt/swift
    fi
  fi
  # Android tasks name the NDK at one fixed path on every machine, so the
  # host's NDK location never reaches task identity. Link the newest installed
  # NDK of the pinned major release there; the image's default NDK may be an
  # older one.
  ndk_major="$(sed -n 's/.*"androidNDKMajor": \([0-9]*\).*/\1/p' \
    "$root/swift-sdk/toolchain-inputs.json")"
  android_home="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}}"
  ndk="$(find "$android_home/ndk" -mindepth 1 -maxdepth 1 -name "$ndk_major.*" \
    2>/dev/null | sort -V | tail -n 1)"
  if [[ -z "$ndk" ]]; then
    echo "collider-setup: no Android NDK r$ndk_major under $android_home/ndk; Android tasks will fail" >&2
  elif [[ "$(readlink /opt/android-ndk 2>/dev/null)" != "$ndk" ]]; then
    echo "collider-setup: linking /opt/android-ndk to $ndk..." >&2
    sudo ln -sfn "$ndk" /opt/android-ndk
  fi
fi

# Both roles run the React Native workspace under the pinned Bun.
"$root/tools/install-bun.sh"

# 2. Validate the host compiler.
if ! toolchain_present; then
  # Show the host environment's own reason.
  # shellcheck source=tools/host-env.sh
  ( source "$host_env" ) || true
  exit 127
fi

# 3. Build the optimized collider binary with the native host compiler. The
#    workspace launcher also records the exact source/toolchain fingerprint it
#    built so the first installed invocation starts current.
echo "collider-setup: building collider (release)..." >&2
COLLIDER_REFRESH_ONLY=1 "$root/tools/collider-launcher.sh"

# 4. Install / repair the `collider` launcher on PATH.
install_launcher() {
  local bin_dir="${XDG_BIN_HOME:-$HOME/.local/bin}"
  local target="$bin_dir/collider"
  mkdir -p "$bin_dir"

  local desired
  IFS= read -r -d '' desired <<'LAUNCHER' || true
#!/usr/bin/env bash
# collider workspace shim — installed by collider-setup.sh. The implementation
# lives in the active checkout so every clone supplies its current launcher.
set -euo pipefail

dir="$PWD"
root=""
while [[ "$dir" != / ]]; do
  if [[ -f "$dir/collider-setup.sh" && -f "$dir/collider/Package.swift" ]]; then
    root="$dir"
    break
  fi
  dir="$(dirname "$dir")"
done
if [[ -z "$root" ]]; then
  echo "collider: not inside a Nucleus workspace (no clone at or above $PWD)" >&2
  exit 1
fi

export NUCLEUS_WORKSPACE_ROOT="$root"
exec "$root/tools/collider-launcher.sh" "$@"
LAUNCHER
  desired="${desired%$'\n'}"

  if [[ -f "$target" ]] && [[ "$(cat "$target")" == "$desired" ]] \
     && [[ -x "$target" ]]; then
    echo "collider-setup: launcher already current at $target" >&2
  else
    local tmp="$bin_dir/.collider.$$"
    printf '%s\n' "$desired" >"$tmp"
    chmod 0755 "$tmp"
    mv -f "$tmp" "$target"
    echo "collider-setup: installed launcher at $target" >&2
  fi

  case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *)
      echo "collider-setup: add $bin_dir to your PATH to run 'collider' from anywhere:" >&2
      echo "    export PATH=\"$bin_dir:\$PATH\"" >&2
      ;;
  esac
}
install_launcher

echo "collider-setup: done. Run 'collider doctor', then 'collider build'." >&2
