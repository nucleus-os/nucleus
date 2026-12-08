#!/usr/bin/env bash
# Packages one Linux CEF binary distribution: the unpacked official minimal
# distribution is read from $NUCLEUS_CEF_UNPACKED, and the package is written
# to $NUCLEUS_CEF_DISTRIBUTION.
set -euo pipefail

if [[ $# -ne 2 || "$1" != package ]]; then
  echo "error: expected: package <arm64|x86_64>" >&2
  exit 64
fi
case "$2" in
  arm64)
    triple=aarch64-linux-gnu
    loader=ld-linux-aarch64.so.1
    machine=AArch64
    ;;
  x86_64)
    triple=x86_64-linux-gnu
    loader=ld-linux-x86-64.so.2
    machine='Advanced Micro Devices X86-64'
    ;;
  *)
    echo "error: unsupported CEF architecture: $2" >&2
    exit 64
    ;;
esac
unpacked="${NUCLEUS_CEF_UNPACKED:-}"
distribution="${NUCLEUS_CEF_DISTRIBUTION:-}"
if [[ -z "$unpacked" || -z "$distribution" \
    || ! -f "$unpacked/Release/libcef.so" \
    || ! -f "$unpacked/include/cef_version_info.h" \
    || ! -d "$unpacked/Resources" \
    || ! -d "$distribution" || ! -w "$distribution" \
    || -z "${NUCLEUS_CEF_HOST_LIBRARIES:-}" \
    || -z "${NUCLEUS_CEF_MAJOR_VERSION:-}" ]]; then
  echo "error: package requires the unpacked distribution, a writable package directory, and the declared host libraries and version" >&2
  exit 64
fi

find "$distribution" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
find "$unpacked" -mindepth 1 -maxdepth 1 -exec cp -a {} "$distribution/" \;
# Nucleus renders through the GPU or not at all, so the software Vulkan
# fallback does not ship.
rm -f "$distribution"/Release/libvk_swiftshader.so "$distribution"/Release/vk_swiftshader_icd.json
# The official build carries full debug information.
llvm-strip --strip-debug "$distribution"/Release/libcef.so
# CEF looks for its resources beside libcef.so.
for resource in "$distribution"/Resources/*; do
  ln -s "../Resources/$(basename "$resource")" "$distribution/Release/$(basename "$resource")"
done

llvm-readelf -h "$distribution"/Release/libcef.so \
  | grep -Eq "^[[:space:]]*Machine:[[:space:]]+${machine}\$"
allowed=" ${NUCLEUS_CEF_HOST_LIBRARIES} ${loader} "
llvm-readelf -d "$distribution"/Release/libcef.so \
  | sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p' \
  | while read -r library; do
      if [[ "$allowed" != *" $library "* ]]; then
        echo "error: libcef.so needs $library, which is not a declared host library" >&2
        exit 65
      fi
    done

# An external consumer compiles against the distribution's headers and links
# libcef.so for the target. Its dependencies are host-owned desktop libraries
# the builder does not carry, so the consumer is linked, not run.
work="$(mktemp -d)"
cat > "$work/consumer.c" <<EOF
#include "include/cef_version_info.h"
int main(void) { return cef_version_info(0) == ${NUCLEUS_CEF_MAJOR_VERSION} ? 0 : 1; }
EOF
clang --target="$triple" -fuse-ld=lld -I "$distribution" "$work/consumer.c" \
  -L "$distribution"/Release -Wl,-rpath,'$ORIGIN' -lcef -o "$work/consumer"
llvm-readelf -h "$work/consumer" \
  | grep -Eq "^[[:space:]]*Machine:[[:space:]]+${machine}\$"
