#!/usr/bin/env bash
# Workspace-owned Collider launcher. The installed `collider` shim delegates
# here so launcher behavior always comes from the active checkout.
set -euo pipefail

root="${NUCLEUS_WORKSPACE_ROOT:-}"
if [[ -z "$root" || ! -f "$root/collider/Package.swift" ]]; then
  dir="$PWD"
  root=""
  while [[ "$dir" != / ]]; do
    if [[ -f "$dir/collider-setup.sh" && -f "$dir/collider/Package.swift" ]]; then
      root="$dir"
      break
    fi
    dir="$(dirname "$dir")"
  done
fi
if [[ -z "$root" ]]; then
  echo "collider: not inside a Nucleus workspace (no clone at or above $PWD)" >&2
  exit 1
fi
# The clone's identity below is its path, so a clone reached through a symbolic
# link is the same clone: resolve it, as the builder launcher does.
root="$(cd "$root" && pwd -P)"

export NUCLEUS_WORKSPACE_ROOT="$root"
host_env="$root/tools/host-env.sh"
# Report why, not merely that. The host environment fails for reasons that are
# specific and actionable — a missing toolchain, an unreadable source graph, a
# repository another account owns — and a generic message sends every one of
# them to the same wrong remedy.
if ! host_env_error="$( ( source "$host_env" ) 2>&1 >/dev/null )"; then
  echo "collider: the host build environment is unavailable" >&2
  if [[ -n "$host_env_error" ]]; then
    while IFS= read -r host_env_line; do
      echo "collider:   $host_env_line" >&2
    done <<<"$host_env_error"
  fi
  echo "collider: if the toolchain itself is absent, run $root/collider-setup.sh" >&2
  exit 1
fi
source "$host_env"

pkg="$root/collider"
if [[ "$(uname -s)" == Darwin ]]; then
  application_support_root="$HOME/Library/Application Support/Nucleus/Collider"
  cache_root="$HOME/Library/Caches/Nucleus/Collider"
  developer_root="$HOME/Library/Developer/Nucleus/Collider"
else
  application_support_root="${XDG_CONFIG_HOME:-$HOME/.config}/nucleus/collider"
  cache_root="${XDG_CACHE_HOME:-$HOME/.cache}/nucleus/collider"
  developer_root="${XDG_STATE_HOME:-$HOME/.local/state}/nucleus/collider"
fi
swiftpm_security_root="$application_support_root/swiftpm/security"
swiftpm_cache_root="$cache_root/swiftpm"
# One scratch and one fingerprint per clone. The builder refreshes this
# executable from CI's checkout and from the authoritative one, and SwiftPM
# records absolute source paths in its incremental state, so a single scratch
# has each of those rebuild the other's work on every alternation -- the same
# thrash the task graph's scratch had, in the launcher that runs before it.
if command -v sha256sum >/dev/null 2>&1; then
  clone_identity="$(printf '%s' "$root" | sha256sum | cut -c1-16)"
else
  clone_identity="$(printf '%s' "$root" | shasum -a 256 | cut -c1-16)"
fi
scratch_root="$developer_root/build/collider-cli/$clone_identity"
bin="$scratch_root/debug/collider"
fingerprint_file="$application_support_root/launcher/collider-source-$clone_identity.sha256"
# The pinned SwiftPM fork, built for this host from the revision the Linux
# overlay carries. Collider asks it for the package graph its catalog
# consumes, so the host and the containers answer package-graph questions
# with one implementation. Built per account, like Collider itself: an account
# never executes a binary another account produced.
driver_source="$root/swift-sdk/source/swift-package-manager"
driver_scratch_root="$developer_root/build/swiftpm-driver/$clone_identity"
driver_bin="$driver_scratch_root/release/swift-package-manager"
driver_fingerprint_file="$application_support_root/launcher/swiftpm-driver-release-source-$clone_identity.sha256"
# What Collider reads to find the driver: the executable, the fingerprint of the
# sources it was built from, the fork revision, and the toolchain it compiles
# manifests with. Written only after a successful build, so it never names an
# executable that does not match it.
driver_descriptor_file="$application_support_root/launcher/swiftpm-driver-$clone_identity.json"
mkdir -p \
  "$swiftpm_security_root" \
  "$swiftpm_cache_root" \
  "$scratch_root" \
  "$driver_scratch_root" \
  "$(dirname "$fingerprint_file")"
hash_standard_input() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{ print $1 }'
  else
    shasum -a 256 | awk '{ print $1 }'
  fi
}

append_repository_state() {
  local repository="$1"
  local label="$2"
  shift 2
  printf 'repository\0%s\0' "$label"
  # Hash the effective tree directly. Encoding index objects plus a working
  # diff represents identical content differently before and after commit;
  # paths, Git modes, and content digests do not. Repository HEAD remains
  # provenance for the checkout as a whole rather than a compiler input.
  # One streaming reader avoids spawning Git once per file. Tracked and
  # untracked paths deliberately share one representation, and missing tracked
  # paths are omitted, so adding or deleting the effective tree and then
  # committing it leaves this byte stream unchanged.
  {
    git -C "$repository" ls-files --cached -z -- "$@"
    git -C "$repository" ls-files --others --exclude-standard -z -- "$@"
  } | /usr/bin/perl -e '
    use strict;
    use warnings;
    my $repository = shift @ARGV;
    local $/ = "\0";
    my %paths;
    while (defined(my $path = <STDIN>)) {
      chop $path;
      $paths{$path} = 1;
    }
    binmode STDOUT;
    for my $path (sort keys %paths) {
      my $full = "$repository/$path";
      my ($mode, $size);
      if (-l $full) {
        my $target = readlink($full);
        defined $target or die "cannot read symlink $full: $!\n";
        $mode = 120000;
        $size = length($target);
        print "file\0$path\0$mode\0$size\0$target";
        next;
      }
      next unless -e $full;
      -f $full or die "unsupported launcher input $full\n";
      $mode = -x $full ? 100755 : 100644;
      $size = -s $full;
      print "file\0$path\0$mode\0$size\0";
      open my $input, "<:raw", $full or die "cannot read $full: $!\n";
      my $buffer;
      while (read($input, $buffer, 1024 * 1024)) { print $buffer; }
      close $input or die "cannot close $full: $!\n";
    }
  ' "$repository"
}

collider_source_fingerprint() {
  local source_repository
  local source_repositories=(
    third-party/container
    third-party/swift-java
    third-party/swift-java-jni-core
  )
  local root_paths=(
    collider/Package.swift
    collider/Package.resolved
    collider/Sources
    collider/engine/Package.swift
    collider/engine/Package.resolved
    collider/engine/Sources
    tools/collider-launcher.sh
    tools/host-env.sh
    tools/host-platform-env.sh
  )
  {
    swiftc --version 2>&1
    append_repository_state "$root" . "${root_paths[@]}"
    # These are the root-owned source repositories in Collider's SwiftPM
    # dependency closure. Remote transitive packages remain SwiftPM-owned.
    for source_repository in "${source_repositories[@]}"; do
      append_repository_state "$root/$source_repository" "$source_repository" .
    done
  } | hash_standard_input
}

swiftpm_driver_fingerprint() {
  {
    swiftc --version 2>&1
    append_repository_state "$root" . tools/collider-launcher.sh
    append_repository_state "$driver_source" swift-package-manager .
  } | hash_standard_input
}

# Git supplies the committed, modified, staged, and untracked identity of
# Collider's compilation closure. SwiftPM remains the sole builder; the launcher
# only avoids asking it to re-plan a source/toolchain state it has already built.
fingerprint="$(collider_source_fingerprint)"
recorded_fingerprint=""
if [[ -r "$fingerprint_file" ]]; then
  recorded_fingerprint="$(<"$fingerprint_file")"
fi
if [[ ! -x "$bin" || "$fingerprint" != "$recorded_fingerprint" ]]; then
  # Say why the executable is being rebuilt. A refresh costs minutes, and the
  # two reasons call for opposite responses: a missing binary means something
  # removed it, while a moved fingerprint means one of Collider's declared
  # compilation inputs actually changed. Reporting only that a build is
  # happening leaves a reader unable to tell an expected refresh from a second
  # one in the same session.
  if [[ ! -x "$bin" ]]; then
    refresh_reason="no executable at $bin"
  else
    refresh_reason="source fingerprint changed"
  fi
  refresh_notice="collider: refreshing the executable ($refresh_reason)"
  # SwiftPM reports planning and construction in thousands of lines that bury
  # whatever the step was asked to do. A group collapses them behind that one
  # sentence, which is why the sentence becomes the group's title rather than a
  # line above it. The group closes on the failure path too: an unterminated
  # group swallows every remaining line of the step, the error included.
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    echo "::group::$refresh_notice" >&2
  else
    echo "$refresh_notice" >&2
  fi
  refresh_status=0
  # Collider is never delivered and rebuilds on every source change, so it
  # compiles optimized per file rather than whole-module: a one-file edit
  # rebuilds in seconds, and warm planning measured the same either way. The
  # debug configuration is what compiles per file; `-O` optimizes it. A release
  # build told `-no-whole-module-optimization` still plans whole-module
  # dependency files the compiler then never writes, so it fails on any module
  # with no earlier whole-module build.
  swift build \
    --package-path "$pkg" \
    --cache-path "$swiftpm_cache_root" \
    --security-path "$swiftpm_security_root" \
    --scratch-path "$scratch_root" \
    --only-use-versions-from-resolved-file \
    -c debug \
    -Xswiftc -O \
    --product collider >&2 || refresh_status=$?
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    echo "::endgroup::" >&2
  fi
  if [[ "$refresh_status" -ne 0 ]]; then
    exit "$refresh_status"
  fi
  fingerprint="$(collider_source_fingerprint)"
  temporary_fingerprint="$fingerprint_file.$$"
  printf '%s\n' "$fingerprint" >"$temporary_fingerprint"
  mv -f "$temporary_fingerprint" "$fingerprint_file"
fi

driver_fingerprint="$(swiftpm_driver_fingerprint)"
recorded_driver_fingerprint=""
if [[ -r "$driver_fingerprint_file" ]]; then
  recorded_driver_fingerprint="$(<"$driver_fingerprint_file")"
fi
if [[ ! -x "$driver_bin" || "$driver_fingerprint" != "$recorded_driver_fingerprint" ]]; then
  if [[ ! -x "$driver_bin" ]]; then
    refresh_reason="no release executable at $driver_bin"
  else
    refresh_reason="source fingerprint changed"
  fi
  refresh_notice="collider: refreshing the host SwiftPM driver ($refresh_reason)"
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    echo "::group::$refresh_notice" >&2
  else
    echo "$refresh_notice" >&2
  fi
  refresh_status=0
  swift build \
    --package-path "$driver_source" \
    --cache-path "$swiftpm_cache_root" \
    --security-path "$swiftpm_security_root" \
    --scratch-path "$driver_scratch_root" \
    --only-use-versions-from-resolved-file \
    -c release \
    --product swift-package-manager >&2 || refresh_status=$?
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    echo "::endgroup::" >&2
  fi
  if [[ "$refresh_status" -ne 0 ]]; then
    exit "$refresh_status"
  fi
  driver_fingerprint="$(swiftpm_driver_fingerprint)"
  temporary_fingerprint="$driver_fingerprint_file.$$"
  printf '%s\n' "$driver_fingerprint" >"$temporary_fingerprint"
  mv -f "$temporary_fingerprint" "$driver_fingerprint_file"
fi
# The descriptor names the revision as well as the build, and a revision can
# change without the sources changing -- an amended or rebased commit -- so it
# is refreshed on every run rather than only after a build.
driver_revision="$(git -C "$driver_source" rev-parse HEAD)"
if [[ -n "$(git -C "$driver_source" status --porcelain --untracked-files=normal)" ]]; then
  driver_revision="$driver_revision-modified"
fi
# Both paths are written into JSON strings verbatim, so neither may hold a
# character JSON would have to escape.
for descriptor_path in "$driver_bin" "$SWIFT_TOOLCHAIN/bin"; do
  if [[ "$descriptor_path" == *[\"\\]* ]]; then
    echo "collider: cannot describe the SwiftPM driver at $descriptor_path" >&2
    exit 1
  fi
done
temporary_descriptor="$driver_descriptor_file.$$"
printf '{"executable":"%s","fingerprint":"%s","revision":"%s","toolchainBinary":"%s"}\n' \
  "$driver_bin" "$driver_fingerprint" "$driver_revision" "$SWIFT_TOOLCHAIN/bin" \
  >"$temporary_descriptor"
if ! cmp -s "$temporary_descriptor" "$driver_descriptor_file"; then
  mv -f "$temporary_descriptor" "$driver_descriptor_file"
else
  rm -f "$temporary_descriptor"
fi
export NUCLEUS_HOST_SWIFTPM_DRIVER_DESCRIPTOR="$driver_descriptor_file"

if [[ "${COLLIDER_REFRESH_ONLY:-0}" == 1 ]]; then
  exit 0
fi

export COLLIDER_ENTRYPOINT=workspace-launcher
exec "$bin" "$@"
