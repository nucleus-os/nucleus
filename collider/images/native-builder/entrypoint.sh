#!/usr/bin/env bash
set -euo pipefail

case "${1:-}" in
  swiftpm)
    shift
    if [[ -n "${NUCLEUS_SWIFTPM_SCRATCH:-}" ]]; then
      input=${NUCLEUS_SWIFTPM_INPUT:?}
      scratch=$NUCLEUS_SWIFTPM_SCRATCH
      products=${NUCLEUS_SWIFTPM_PRODUCTS:?}
      host_products=${NUCLEUS_SWIFTPM_HOST_PRODUCTS:?}
      mkdir -p "$scratch/.collider" "$products"
      if [[ -n "${NUCLEUS_SWIFTPM_RETAIN_CONTEXTS:-}" ]]; then
        retain_contexts=$NUCLEUS_SWIFTPM_RETAIN_CONTEXTS
        workspace_root=${NUCLEUS_SWIFTPM_WORKSPACE_ROOT:-/swiftpm-workspace}
        if [[ ! "$retain_contexts" =~ ^[1-9][0-9]*$ \
            || "$workspace_root" != /* \
            || "$workspace_root" == *..* \
            || "$(dirname "$scratch")" != "$workspace_root" \
            || ! "$(basename "$scratch")" =~ ^[0-9a-f]{64}$ ]]; then
          echo "error: invalid SwiftPM workspace retention configuration" >&2
          exit 64
        fi
        touch "$scratch"
        workspace_contexts=()
        for workspace_context in "$workspace_root"/*; do
          if [[ -d "$workspace_context" \
              && "$(basename "$workspace_context")" =~ ^[0-9a-f]{64}$ ]]; then
            workspace_contexts+=("$workspace_context")
          fi
        done
        if (( ${#workspace_contexts[@]} > retain_contexts )); then
          previous_ifs=$IFS
          IFS=$'\n'
          workspace_contexts=($(ls -dt "${workspace_contexts[@]}"))
          IFS=$previous_ifs
          for ((index = retain_contexts;
              index < ${#workspace_contexts[@]}; index++)); do
            rm -rf -- "${workspace_contexts[$index]}"
          done
        fi
      fi
      if [[ -f "$input/.collider/dependencies-resolved" ]] \
          && ! cmp -s \
              "$input/.collider/dependencies-resolved" \
              "$scratch/.collider/dependencies-resolved"; then
        for name in artifacts checkouts repositories workspace-state.json; do
          rm -rf "$scratch/$name"
          if [[ -e "$input/$name" ]]; then
            cp -a "$input/$name" "$scratch/$name"
          fi
        done
        cp "$input/.collider/dependencies-resolved" \
          "$scratch/.collider/dependencies-resolved"
      fi
      export_products=0
      for argument in "$@"; do
        if [[ "$argument" == --show-bin-path \
            || "$argument" == --export-products ]]; then
          export_products=1
          break
        fi
      done
      if [[ "$export_products" == 1 ]]; then
        bin_path=$("$@")
        driver_metadata=$(mktemp -d)
        if [[ -d "$products/.collider-driver" ]]; then
          cp -R "$products/.collider-driver" "$driver_metadata/"
        fi
        find "$products" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
        # The export root is a macOS bind mount. Copy the product tree and its
        # symlinks, but do not ask Linux to restore source timestamps or
        # ownership on the mount point; those metadata operations are not part
        # of the artifact and are rejected by the host filesystem boundary.
        cp -R "$bin_path"/. "$products"/
        if [[ -d "$driver_metadata/.collider-driver" ]]; then
          cp -R "$driver_metadata/.collider-driver" "$products/"
        fi
        rm -rf -- "$driver_metadata"
        printf '%s\n' "$host_products"
        exit 0
      fi
    fi
    ;;
  javascript)
    if [[ ! -f package.json || ! -f bun.lock ]]; then
      echo "error: working directory is not the Nucleus React Native workspace" >&2
      exit 64
    fi
    shift
    ;;
  wayland-generate)
    if [[ ! -x /native-wayland/bin/wayland-scanner ]]; then
      echo "error: produced wayland-scanner is not mounted" >&2
      exit 64
    fi
    if [[ ! -d Protocols || ! -d Sources/SwiftWaylandGenerator ]]; then
      echo "error: working directory is not the swift-wayland source root" >&2
      exit 64
    fi
    shift
    ;;
  extract-gn)
    if [[ "$#" -ne 1 \
        || ! -f /archive/gn-linux-arm64.zip \
        || ! -d /output \
        || ! -w /output ]]; then
      echo "error: extract-gn requires /archive/gn-linux-arm64.zip and writable /output" >&2
      exit 64
    fi
    unzip -o /archive/gn-linux-arm64.zip gn -d /output
    chmod 0755 /output/gn
    exit 0
    ;;
  skia-linux | skia-android)
    if [[ ! -d /build || ! -w /build ]]; then
      echo "error: /build is not the writable external native build root" >&2
      exit 64
    fi
    if [[ ! -d /ccache || ! -w /ccache ]]; then
      echo "error: /ccache is not the writable compiler cache" >&2
      exit 64
    fi
    if [[ ! -f /src/DEPS ]]; then
      echo "error: /src is not the complete read-only Skia checkout" >&2
      exit 64
    fi
    # GN is mounted from the storage it was installed into. It used to be
    # written into the source tree and read back out of /src, which a read-only
    # checkout cannot supply.
    if [[ ! -x /gn/gn ]]; then
      echo "error: /gn does not carry the installed gn executable" >&2
      exit 64
    fi
    shift
    ;;
  skia-export)
    shift
    if [[ ! -d /build || ! -d /export || ! -w /export || "$#" -eq 0 ]]; then
      echo "error: skia-export requires build and export roots plus archive names" >&2
      exit 64
    fi
    for archive in "$@"; do
      if [[ "$archive" == */* || ! -f "/build/$archive" ]]; then
        echo "error: missing Skia archive: $archive" >&2
        exit 66
      fi
    done
    find /export -mindepth 1 -maxdepth 1 -delete
    for archive in "$@"; do
      install --mode=0644 "/build/$archive" "/export/$archive"
    done
    exit 0
    ;;
  skia-sdk-library)
    # One static library from a Skia build's archives, for the SDK's Linux
    # artifact bundle. llvm-ar writes the symbol index for any ELF target, so
    # the arm64 builder merges the x86_64 archives too.
    shift
    if [[ ! -d /build || ! -d /export || ! -w /export || "$#" -eq 0 ]]; then
      echo "error: skia-sdk-library requires build and export roots plus archive names" >&2
      exit 64
    fi
    find /export -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    {
      echo "create /export/libNucleusSkia.a"
      for archive in "$@"; do
        if [[ "$archive" == */* || ! -f "/build/$archive" ]]; then
          echo "error: missing Skia archive: $archive" >&2
          exit 66
        fi
        echo "addlib /build/$archive"
      done
      echo "save"
      echo "end"
    } > /tmp/skia-sdk-library.mri
    llvm-ar -M < /tmp/skia-sdk-library.mri
    exit 0
    ;;
  skia-sdk-headers)
    # The Skia headers the SDK's bridges include on Linux, found by the
    # compiler rather than listed, copied under the Skia checkout or its
    # dependencies' relative paths. The arguments are the search path as
    # `-I <dir>` pairs, then `--` and the bridge sources, each beside its own
    # include/ tree. The bridges' Swift import annotations come from the
    # toolchain's <swift/bridging>, which the bundle carries too: a stock
    # Linux toolchain's clang does not search its own include directory.
    shift
    search=()
    while [[ "$#" -gt 0 && "$1" != "--" ]]; do
      if [[ "$1" != "-I" || "$#" -lt 2 ]]; then
        echo "error: skia-sdk-headers expects -I <dir> pairs before --" >&2
        exit 64
      fi
      search+=(-I "$2")
      shift 2
    done
    if [[ "$#" -gt 0 ]]; then
      shift
    fi
    if [[ ! -d /skia || ! -d /skia-deps || ! -d /export || ! -w /export \
        || "${#search[@]}" -eq 0 || "$#" -eq 0 ]]; then
      echo "error: skia-sdk-headers requires Skia, dependency, and export roots, a search path, and bridge sources" >&2
      exit 64
    fi
    find /export -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    for bridge in "$@"; do
      clang++ -std=c++20 -DSK_GRAPHITE -DSK_VULKAN -DNDEBUG -DSK_GAMMA_APPLY_TO_A8 \
        -DSK_ALLOW_STATIC_GLOBAL_INITIALIZERS=1 -MM -MT bridge -MF /tmp/bridge.d \
        -I "$(dirname "$bridge")/include" -I /opt/swift/usr/include \
        "${search[@]}" "$bridge"
      sed -e 's/^bridge://' -e 's/\\$//' /tmp/bridge.d | tr ' ' '\n' | while read -r header; do
        case "$header" in
          /skia/*) relative="${header#/skia/}" ;;
          /skia-deps/*) relative="${header#/skia-deps/}" ;;
          /opt/swift/usr/include/*) relative="${header#/opt/swift/usr/include/}" ;;
          *) continue ;;
        esac
        install -D --mode=0644 "$header" "/export/$relative"
      done
    done
    exit 0
    ;;
  react-native)
    if [[ ! -d /build || ! -w /build ]]; then
      echo "error: /build is not the writable external native build root" >&2
      exit 64
    fi
    if [[ ! -d /ccache || ! -w /ccache ]]; then
      echo "error: /ccache is not the writable compiler cache" >&2
      exit 64
    fi
    if [[ ! -d /react-native/ReactCommon \
        || ! -d /core-cmake ]]; then
      echo "error: React Native builder inputs are incomplete" >&2
      exit 64
    fi
    shift
    ;;
  wayland)
    if [[ ! -d /build || ! -w /build \
        || ! -d /ccache || ! -w /ccache ]]; then
      echo "error: wayland requires writable build and compiler-cache workspaces" >&2
      exit 64
    fi
    if [[ -z "${NUCLEUS_WAYLAND_SDK:-}" \
        || ! -d "${NUCLEUS_WAYLAND_SDK}" \
        || ! -w "${NUCLEUS_WAYLAND_SDK}" ]]; then
      echo "error: NUCLEUS_WAYLAND_SDK is not the writable target Wayland SDK root" >&2
      exit 64
    fi
    if [[ ! -f /src/meson.build || ! -f /src/protocol/wayland.xml ]]; then
      echo "error: /src is not the complete read-only Wayland checkout" >&2
      exit 64
    fi
    shift
    ;;
  *)
    echo "error: expected builder mode: swiftpm, javascript, wayland-generate, extract-gn, skia-linux, skia-android, skia-export, skia-sdk-library, skia-sdk-headers, react-native, or wayland" >&2
    exit 64
    ;;
esac

if [[ $# -eq 0 ]]; then
  echo "error: native builder mode has no command" >&2
  exit 64
fi

exec "$@"
