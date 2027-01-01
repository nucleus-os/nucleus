#!/usr/bin/env bash
# Records how UIScrollView moves, for Bitmeadow's scroll engine to match. Run it
# on a Mac with Xcode: `record.sh DIRECTORY [NAME]` writes one CSV file per
# gesture whose name contains NAME, and `record.sh clean` deletes the
# simulators it made. No window opens.
source=$(cd "$(dirname "$0")" && pwd)
shards=3
ids() {
  xcrun simctl list devices | sed -nE 's/.*bitmeadow-scroll-reference[^ ]* \(([-A-F0-9]+)\).*/\1/p'
}
if [[ ${1:-} == clean ]]; then
  for id in $(ids); do xcrun simctl shutdown "$id" 2>/dev/null; xcrun simctl delete "$id"; done; exit
fi
[[ -n ${1:-} ]] || { echo "usage: record.sh DIRECTORY [NAME] | clean" >&2; exit 2; }
mkdir -p "$1"
out=$(cd "$1" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R "$source/App" "$source/UITests" "$source/ScrollReference.xcodeproj" "$work/"
cd "$work" || exit 1
xcodebuild build-for-testing -project ScrollReference.xcodeproj -scheme UITests -destination 'generic/platform=iOS Simulator' -derivedDataPath build ARCHS=arm64 > build.log 2>&1 || { grep -E "error:" build.log | head -20; tail -5 build.log; exit 1; }
while (( $(ids | wc -l) < shards )); do
  xcrun simctl create "bitmeadow-scroll-reference-$(ids | wc -l | tr -d ' ')" "iPhone 17" com.apple.CoreSimulator.SimRuntime.iOS-27-0 > /dev/null
done
mkdir results
i=0
for id in $(ids); do
  ( xcrun simctl boot "$id" 2>/dev/null; xcrun simctl bootstatus "$id" > /dev/null
    xcrun simctl uninstall "$id" cloud.bitmeadow.scrollreference
    [[ -n ${2:-} ]] && export TEST_RUNNER_ONLY="$2"
    TEST_RUNNER_SHARD=$i TEST_RUNNER_SHARDS=$shards xcodebuild test-without-building -project ScrollReference.xcodeproj -scheme UITests -destination "id=$id" -derivedDataPath build -resultBundlePath results/$i.xcresult -parallel-testing-enabled NO > test$i.log 2>&1 || { grep -E "error:|failed" test$i.log | head; tail -3 test$i.log; }
    cp "$(xcrun simctl get_app_container "$id" cloud.bitmeadow.scrollreference data)"/Documents/*.csv "$out/" 2>/dev/null ) &
  i=$((i + 1))
done
wait
find "$out" -name "*.csv" | wc -l
