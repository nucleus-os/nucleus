#!/bin/bash
set -euo pipefail

readonly script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly contract="$script_directory/contract.json"
readonly starter_source="$script_directory/container-system-start"
readonly plist_template="$script_directory/com.nucleus.container-system-start.plist.in"
readonly service_label="$(
  /usr/bin/plutil -extract launchd.label raw -o - "$contract"
)"

if [[ $EUID -eq 0 ]]; then
  echo "error: run this installer as the logged-in builder user, without sudo" >&2
  exit 77
fi

if [[ $# -ne 0 ]]; then
  echo "usage: $0" >&2
  exit 64
fi

readonly service_user="$(/usr/bin/id -un)"
readonly service_uid="$(/usr/bin/id -u)"
readonly service_home="$(
  /usr/bin/dscl . -read "/Users/$service_user" NFSHomeDirectory \
    | /usr/bin/sed 's/^NFSHomeDirectory: //'
)"
# Data roots come from the machine-wide build store where one is installed,
# because two accounts execute on that host and the state they share belongs to
# neither home. The launch agent stays per-user regardless: a launchd agent is a
# property of a login session, not of the data it manages.
readonly build_store=/Library/Nucleus/Collider
if [[ -d "$build_store" ]]; then
  readonly application_support_root="$build_store/configuration"
  readonly developer_root="$build_store/state"
  readonly cache_root="$build_store/cache"
  readonly logs_root="$build_store/logs"
else
  readonly application_support_root="$service_home/Library/Application Support/Nucleus/Collider"
  readonly developer_root="$service_home/Library/Developer/Nucleus/Collider"
  readonly cache_root="$service_home/Library/Caches/Nucleus/Collider"
  readonly logs_root="$service_home/Library/Logs/Nucleus/Collider"
fi
readonly service_support_root="$application_support_root/service"
readonly starter_target="$service_support_root/container-system-start"
readonly app_root="$developer_root/apple-container"
readonly service_logs="$logs_root/service"
readonly standard_output_path="$service_logs/apple-container-apiserver.log"
readonly standard_error_path="$service_logs/apple-container-apiserver.error.log"
readonly agent_directory="$service_home/Library/LaunchAgents"
readonly agent_target="$agent_directory/$service_label.plist"

install_derived_file() {
  local source_file="$1"
  local destination_file="$2"
  local destination_mode="$3"

  if [[ -e "$destination_file" || -L "$destination_file" ]]; then
    [[ -f "$destination_file" && ! -L "$destination_file" ]] \
      || { echo "error: derived service target is not a regular file: $destination_file" >&2; exit 73; }
    if /usr/bin/cmp -s "$source_file" "$destination_file"; then
      /bin/chmod "$destination_mode" "$destination_file"
      return
    fi
    /bin/rm -f "$destination_file"
  fi
  /usr/bin/install -m "$destination_mode" "$source_file" "$destination_file"
}

if [[ ! -d "$service_home" ]]; then
  echo "error: current-user home is absent: $service_home" >&2
  exit 72
fi
if /bin/launchctl print "gui/$service_uid" >/dev/null 2>&1; then
  readonly service_domain="gui/$service_uid"
elif /bin/launchctl print "user/$service_uid" >/dev/null 2>&1; then
  readonly service_domain="user/$service_uid"
else
  echo "error: no per-user launchd domain exists for $service_user" >&2
  echo "error: root provisioning must bootstrap user/$service_uid first" >&2
  exit 69
fi

readonly expected_container_version="$(
  /usr/bin/plutil -extract appleContainer.version raw -o - "$contract"
)"
readonly expected_maximum_open_file_count="$(
  /usr/bin/plutil -extract launchd.maximumOpenFileCount raw -o - "$contract"
)"
readonly template_soft_open_file_count="$(
  /usr/bin/plutil -extract SoftResourceLimits.NumberOfFiles raw -o - \
    "$plist_template"
)"
readonly template_hard_open_file_count="$(
  /usr/bin/plutil -extract HardResourceLimits.NumberOfFiles raw -o - \
    "$plist_template"
)"
readonly host_maximum_open_file_count="$(
  /usr/sbin/sysctl -n kern.maxfilesperproc
)"
if [[ "$template_soft_open_file_count" != "$expected_maximum_open_file_count" \
    || "$template_hard_open_file_count" != "$expected_maximum_open_file_count" ]]; then
  echo "error: container service plist descriptor limits do not match the host contract" >&2
  exit 69
fi
if (( host_maximum_open_file_count < expected_maximum_open_file_count )); then
  echo "error: kern.maxfilesperproc is $host_maximum_open_file_count; expected at least $expected_maximum_open_file_count" >&2
  exit 69
fi
readonly installed_container_version="$(
  /usr/local/bin/container --version \
    | /usr/bin/sed -E 's/^container CLI version ([^ ]+).*/\1/'
)"
if [[ "$installed_container_version" != "$expected_container_version" ]]; then
  echo "error: Apple container $expected_container_version is required; found $installed_container_version" >&2
  exit 69
fi

for required_path in \
  "$application_support_root" \
  "$service_support_root" \
  "$developer_root" \
  "$app_root" \
  "$developer_root/build" \
  "$developer_root/artifacts" \
  "$cache_root" \
  "$cache_root/downloads" \
  "$cache_root/native-sdks" \
  "$cache_root/android-sdks" \
  "$logs_root" \
  "$logs_root/runs" \
  "$service_logs" \
  "$agent_directory"
do
  # Create only what is absent. `install -d` resets an existing directory's
  # mode, and these resolve into the machine build store, whose setgid and
  # group-write bits are what let the reading group see what the builder writes.
  # Provisioning owns those modes; this installer must not flatten them.
  [[ -d "$required_path" ]] || /usr/bin/install -d -m 0755 "$required_path"
  if [[ $(/usr/bin/stat -f '%u' "$required_path") -ne $service_uid ]]; then
    echo "error: $required_path is not owned by $service_user" >&2
    exit 77
  fi
done

# Persistent container disks and incremental build workspaces are deliberately
# reconstructible. Keep this large developer-data root out of Time Machine
# without requiring a privileged fixed-path or volume exclusion.
/usr/bin/tmutil addexclusion "$developer_root"

# The starter exits after Apple Container launches its detached user services.
# Booting out the LaunchAgent alone therefore does not restart the API server or
# reload its persisted image and volume metadata.
/bin/launchctl bootout "$service_domain/$service_label" >/dev/null 2>&1 || true
# Stop unconditionally. After an upgrade the services still running are the
# previous release's, and the new client's health check against them fails:
# gating the stop on that check leaves them registered, and the new release's
# `system start` then finds an API server already registered and exits without
# replacing it. `system stop` deregisters the plugin services regardless of
# health but boots out the API server only when it answers, so its label is
# booted out explicitly as well.
/usr/local/bin/container system stop || true
/bin/launchctl bootout "$service_domain/com.apple.container.apiserver" \
  >/dev/null 2>&1 || true
install_derived_file "$starter_source" "$starter_target" 0755
temporary_agent="$(/usr/bin/mktemp /tmp/nucleus-container-agent.XXXXXX)"
trap '/bin/rm -f "$temporary_agent"' EXIT
/bin/cp "$plist_template" "$temporary_agent"
/usr/bin/plutil -remove ProgramArguments "$temporary_agent"
/usr/bin/plutil -insert ProgramArguments -array "$temporary_agent"
/usr/bin/plutil -insert ProgramArguments.0 -string "$starter_target" "$temporary_agent"
/usr/bin/plutil -replace StandardOutPath -string "$standard_output_path" \
  "$temporary_agent"
/usr/bin/plutil -replace StandardErrorPath -string "$standard_error_path" \
  "$temporary_agent"
/usr/bin/plutil -lint "$temporary_agent" >/dev/null
install_derived_file "$temporary_agent" "$agent_target" 0644

/bin/launchctl bootstrap "$service_domain" "$agent_target"
/bin/launchctl kickstart -k "$service_domain/$service_label"

echo "waiting for the per-user Apple container API server..."
for attempt in {1..60}; do
  if /usr/local/bin/container system status --format json >/dev/null 2>&1; then
    echo "installed persistent Apple container launch agent for $service_user"
    exit 0
  fi
  if (( attempt % 5 == 0 )); then
    echo "  still waiting ($attempt/60)"
  fi
  /bin/sleep 1
done

echo "error: Apple container did not become healthy in $service_domain" >&2
/bin/launchctl print "$service_domain/$service_label" >&2 || true
echo "--- $standard_error_path ---" >&2
/usr/bin/tail -100 "$standard_error_path" >&2 \
  || true
exit 70
