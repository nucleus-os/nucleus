#!/usr/bin/env bash
# Only on the disposable hosted Mac, after the product action. Never run
# test code with the runner's uid or let it write a later publisher's cache.
set -euo pipefail
[[ "$RUNNER_OS" == macOS && "$RUNNER_ENVIRONMENT" == github-hosted ]]
base=$(mktemp -d /private/tmp/nucleus-check.XXXXXXXX)
mkdir "$base/tmp"
git clone --quiet --no-hardlinks --no-checkout . "$base/source"
git -C "$base/source" checkout --quiet --detach "$GITHUB_SHA"
git -C "$base/source" submodule update --init -- third-party/tracy

# No inherited working directory, command files, tools or authentication.
# /private/tmp lives outside the runner home, checkout and step directories.
# Leave the disposable tree to the VM so the runner never walks test output.
chmod 700 "$HOME" "$RUNNER_TEMP" "$GITHUB_WORKSPACE"
sudo -n chown -R nobody "$base"
marker=$(uuidgen)
echo "::stop-commands::$marker"
trap 'echo "::$marker::"' EXIT
cd /
sudo -n -u nobody /usr/bin/env -i HOME="$base" TMPDIR="$base/tmp" \
  PATH=/usr/bin:/bin:/usr/sbin:/sbin GOCACHE="$base/go-build" \
  /bin/bash -eu -o pipefail -c '
    [[ "$(id -un)" == nobody ]]
    for protected in "$@"; do
      [[ ! -r "$protected" && ! -w "$protected" ]] || exit 1
    done
    [[ -z "${ACTIONS_ID_TOKEN_REQUEST_TOKEN-}${GITHUB_TOKEN-}${GITHUB_ENV-}" ]]
    cd "$HOME/source"
    tools/collider --go-tool test -race -count=1 ./...
    (cd collider/cmd && ../../tools/collider setup)
  ' check "$GITHUB_ENV" "$GITHUB_PATH" "$GITHUB_OUTPUT" "$GITHUB_WORKSPACE" "$RUNNER_TEMP" "$HOME"
