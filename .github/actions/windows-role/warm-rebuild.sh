#!/usr/bin/env bash
# Rebuilds both NucleusUI variants of TARGET four ways in one account and
# records each in RECORDS:
#
#   cold    compared with the stored products, with an empty module cache
#   edit    after a private edit, which must execute both and nothing else
#   repeat  unchanged, which must execute nothing
#   warm    without the edit, compared with the stored products again
#
# Usage: warm-rebuild.sh TARGET RECORDS
#
# Run it from a clean checkout of a revision whose products are stored. It
# edits one source there and restores it.
set -euo pipefail

target=$1
records=$2
source=frameworks/ui/Sources/NucleusUI/View.swift
variants=("framework.NucleusUI.sdk.$target" "framework.NucleusUI.release.$target")

git diff --quiet HEAD -- "$source" || { echo "$source has changes" >&2; exit 1; }
mkdir -p "$records"
trap 'git checkout --quiet HEAD -- "$source"' EXIT

# build NAME STATE [FLAG...] builds the variants, requires each to end in
# STATE, and requires every other task to be reused.
build() {
  local name=$1 state=$2
  shift 2
  echo "== $name"
  tools/collider build "$@" --results "$records/$name.json" "${variants[@]}"
  jq -r --arg state "$state" --arg name "$name" '
    [.[] | select(.task | test("^framework\\.NucleusUI\\.(sdk|release)\\."))] as $variants |
    if ($variants | length) != 2 then error("\($name) resolved \($variants | length) variants") else . end |
    ($variants[] | select(.state != $state) | error("\($name): \(.task) is \(.state), not \($state)")),
    (.[] | select((.task | IN($variants[].task) | not) and (.state | IN("hit", "cached") | not)) |
      error("\($name): \(.task) is \(.state)")),
    ($variants[] | "\($name) \(.task) \(.state) in \(.timing.executeSeconds // 0) s")' "$records/$name.json"
}

build cold reproduced --reproduce --await 5m
printf '\nprivate func warmRebuildTrial() -> Int { 1 }\n' >> "$source"
build edit executed
build repeat cached
git checkout --quiet HEAD -- "$source"
build warm reproduced --reproduce --await 5m
