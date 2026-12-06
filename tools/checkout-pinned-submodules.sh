#!/bin/bash
# Materializes every submodule at exactly the commit the superproject pins.
#
# `git submodule update` fetches a missing commit by first fetching every ref
# of the submodule's remote, and only then the commit itself. For a repository
# like swiftlang/llvm-project that is hundreds of thousands of objects across
# release branches no build reads. Fetching the pinned commit by name receives
# only its missing history. A submodule this checkout has never cloned still
# takes a full clone once; every later move is incremental.
#
# The checkout is anonymous: SSH submodule URLs are rewritten to HTTPS for the
# duration of each command, and no credential is stored.
set -euo pipefail

if [[ $# -ne 0 ]]; then
  echo "usage: $0" >&2
  exit 64
fi

readonly anonymous=(-c "url.https://github.com/.insteadOf=git@github.com:" -c protocol.version=2)

# A checkout never deletes the working tree of a submodule the new revision no
# longer declares, and the clean that precedes it ran against the old revision,
# where that path was still tracked. Removing untracked nested repositories here
# keeps a submodule deleted upstream from surviving as untracked source.
git clean -ffdx --quiet
git "${anonymous[@]}" submodule sync --quiet
git config -f .gitmodules --get-regexp '\.path$' | while read -r _ path; do
  pinned="$(git rev-parse "HEAD:$path")"
  if [[ -e "$path/.git" ]]; then
    if ! git -C "$path" cat-file -e "$pinned^{commit}" 2>/dev/null; then
      echo "fetching $path at $pinned"
      git "${anonymous[@]}" -C "$path" fetch --quiet --no-tags origin "$pinned"
    fi
    git "${anonymous[@]}" submodule update --init --force --no-fetch -- "$path"
  else
    echo "cloning $path"
    git "${anonymous[@]}" submodule update --init --force -- "$path"
  fi
  test "$(git -C "$path" rev-parse HEAD)" = "$pinned"
done
git submodule foreach --quiet 'git clean -ffdx --quiet && git reset --hard --quiet'
