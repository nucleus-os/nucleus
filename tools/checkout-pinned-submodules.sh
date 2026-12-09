#!/bin/bash
# Materializes every submodule at exactly the commit the superproject pins.
#
# `git submodule update` fetches a missing commit by first fetching every ref
# of the submodule's remote, and only then the commit itself. For a repository
# like swiftlang/swift that is hundreds of thousands of objects across
# release branches no build reads. Fetching the pinned commit by name receives
# only its missing history. A submodule this checkout has never cloned still
# takes a shallow clone of that commit; every later move is incremental.
#
# With --without-native-sources it leaves out the submodules
# tools/native-source-submodules.txt lists: only building a missing prebuilt
# native dependency reads them.
#
# The checkout is anonymous: SSH submodule URLs are rewritten to HTTPS for the
# duration of each command, and no credential is stored.
set -euo pipefail

skip=()
case "$*" in
  "") ;;
  --without-native-sources)
    while IFS= read -r line; do skip+=("$line"); done \
      < <(grep -v -e '^#' -e '^$' "$(dirname "$0")/native-source-submodules.txt")
    ;;
  *)
    echo "usage: $0 [--without-native-sources]" >&2
    exit 64
    ;;
esac

readonly anonymous=(-c "url.https://github.com/.insteadOf=git@github.com:" -c protocol.version=2)

# A checkout never deletes the working tree of a submodule the new revision no
# longer declares, and the clean that precedes it ran against the old revision,
# where that path was still tracked. Removing untracked nested repositories here
# keeps a submodule deleted upstream from surviving as untracked source.
git clean -ffdx --quiet
git "${anonymous[@]}" submodule sync --quiet
git config -f .gitmodules --get-regexp '\.path$' | while read -r _ path; do
  for skipped in ${skip[@]+"${skip[@]}"}; do
    [[ "$path" == "$skipped" ]] && continue 2
  done
  pinned="$(git rev-parse "HEAD:$path")"
  if [[ -e "$path/.git" ]]; then
    if ! git -C "$path" cat-file -e "$pinned^{commit}" 2>/dev/null; then
      echo "fetching $path at $pinned"
      git "${anonymous[@]}" -C "$path" fetch --quiet --no-tags origin "$pinned"
    fi
    git "${anonymous[@]}" submodule update --init --force --no-fetch -- "$path"
  else
    # Shallow: a build reads the pinned tree, never its history, and a clone
    # with history costs most of a CI job's checkout. A later pin is fetched
    # by commit above, which a shallow clone serves the same way.
    echo "cloning $path"
    git "${anonymous[@]}" submodule update --init --force --depth 1 -- "$path"
  fi
  test "$(git -C "$path" rev-parse HEAD)" = "$pinned"
done
git submodule foreach --quiet 'git clean -ffdx --quiet && git reset --hard --quiet'
