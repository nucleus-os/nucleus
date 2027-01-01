#!/usr/bin/env bash
# Records how NSScrollView moves. Opens a window on the Mac's screen and plays
# scripted scroll events to it: `record-mac.sh DIRECTORY [NAME]` writes one
# CSV file per gesture whose name starts with NAME.
[[ -n ${1:-} ]] || { echo "usage: record-mac.sh DIRECTORY [NAME]" >&2; exit 2; }
source=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$1"
out=$(cd "$1" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/ScrollRecorder.app"
mkdir -p "$app/Contents/MacOS"
plutil -create xml1 "$app/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string cloud.bitmeadow.scrollrecorder "$app/Contents/Info.plist"
plutil -insert CFBundleExecutable -string ScrollRecorder "$app/Contents/Info.plist"
plutil -insert NSHighResolutionCapable -bool true "$app/Contents/Info.plist"
xcrun swiftc -O -swift-version 5 "$source/Mac/main.swift" -o "$app/Contents/MacOS/ScrollRecorder" || exit 1
open -W -n "$app" --args "$out" ${2:+"$2"}
find "$out" -name "*.csv" | wc -l
