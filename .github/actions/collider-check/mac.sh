#!/usr/bin/env bash
# Only on the disposable hosted Mac, after the product action. Never run
# test code with the runner's uid or let it write a later publisher's cache.
# PACKAGES and SKIP select the tests, all of them by default. CHECKOUT holds
# the lines of a sparse checkout, for a run that must read nothing else.
set -euo pipefail
[[ "$RUNNER_OS" == macOS && "$RUNNER_ENVIRONMENT" == github-hosted ]]
base=$(mktemp -d /private/tmp/bitmeadow-check.XXXXXXXX)
mkdir "$base/tmp"
git clone --quiet --no-hardlinks --no-checkout . "$base/source"
if [[ -n "${CHECKOUT-}" ]]; then
  git -C "$base/source" sparse-checkout set --no-cone --stdin <<< "$CHECKOUT"
fi
git -C "$base/source" checkout --quiet --detach "$GITHUB_SHA"
git -C "$base/source" submodule update --init -- third-party/tracy

# No inherited working directory, command files, tools or authentication.
# /private/tmp lives outside the runner home, checkout and step directories.
# Leave the disposable tree to the VM so the runner never walks test output.
chmod 700 "$HOME" "$RUNNER_TEMP" "$GITHUB_WORKSPACE"
# The test account has no password, admin membership or log-store access.
# Give it a read-only stream of Collider sandbox denials. Only the runner
# can write the file and no test can supply a predicate or command.
reports=$(mktemp /private/tmp/bitmeadow-reports.XXXXXXXX)
chmod 644 "$reports"
/usr/bin/log stream --style ndjson --predicate 'sender == "Sandbox" AND eventMessage CONTAINS "collider-"' > "$reports" &
logger=$!
trap 'kill "$logger" || true' EXIT
account=/Users/bitmeadowcheck
uid=$(dscl . -list /Users UniqueID | awk 'BEGIN { n=501 } $2 >= n && $2 < 60000 { n=$2+1 } END { print n }')
! id bitmeadowcheck >/dev/null 2>&1 || exit 1
sudo -n dscl . -create "$account"
sudo -n dscl . -create "$account" UniqueID "$uid"
sudo -n dscl . -create "$account" PrimaryGroupID 20
sudo -n dscl . -create "$account" NFSHomeDirectory "$base"
sudo -n dscl . -create "$account" UserShell /usr/bin/false
sudo -n chown -R bitmeadowcheck "$base"
marker=$(uuidgen)
echo "::stop-commands::$marker"
trap 'kill "$logger" || true; echo "::$marker::"' EXIT
cd /
sudo -n -u bitmeadowcheck /usr/bin/env -i HOME="$base" TMPDIR="$base/tmp" \
  COLLIDER_TEST_SANDBOX_LOG="$reports" PATH=/usr/bin:/bin:/usr/sbin:/sbin GOCACHE="$base/go-build" \
  PACKAGES="${PACKAGES:-./...}" SKIP="${SKIP-}" \
  /bin/bash -eu -o pipefail -c '
    [[ "$(id -un)" == bitmeadowcheck ]]
    ! id -Gn | grep -qw admin || exit 1
    [[ -r "$COLLIDER_TEST_SANDBOX_LOG" && ! -w "$COLLIDER_TEST_SANDBOX_LOG" ]]
    for protected in "$@"; do
      [[ ! -r "$protected" && ! -w "$protected" ]] || exit 1
    done
    [[ -z "${ACTIONS_ID_TOKEN_REQUEST_TOKEN-}${GITHUB_TOKEN-}${GITHUB_ENV-}" ]]
    cd "$HOME/source"
    # The offline CLI dependency check also loads modules exclusive to other hosts.
    tools/collider --go-tool mod download
    read -ra packages <<< "$PACKAGES"
    options=(-race -count=1)
    if [[ -n "$SKIP" ]]; then
      options+=(-skip "$SKIP")
    fi
    tools/collider --go-tool test "${options[@]}" "${packages[@]}"
    (cd collider/cmd && ../../tools/collider setup)
  ' check "$GITHUB_ENV" "$GITHUB_PATH" "$GITHUB_OUTPUT" "$GITHUB_WORKSPACE" "$RUNNER_TEMP" "$HOME"
