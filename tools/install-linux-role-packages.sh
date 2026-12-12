#!/usr/bin/env bash
# Install the Linux role's declared packages, and bubblewrap for the build
# sandbox, on a CI runner.
#
# Use the runner's Ubuntu mirror for every operation. Extra feeds on the
# hosted image can fail independently and supply none of the role inputs.
# If the image lacks its Ubuntu sources, use the signed archive directly.
set -euo pipefail

roles=${1:?usage: install-linux-role-packages.sh ROLES_JSON}
mapfile -t packages < <(python3 -I -c 'import json, sys; print("\n".join(json.load(open(sys.argv[1]))["linux-x86_64"]["packages"]))' "$roles")
packages+=(bubblewrap)

# The packages apt has no candidate for.
missing() {
	local package policy
	for package in "${packages[@]}"; do
		# Read the whole policy first: grep -q would exit at its match and,
		# under pipefail, apt-cache's SIGPIPE would fail the pipeline.
		policy=$(apt-cache "${apt_options[@]}" policy "$package" 2>/dev/null)
		if ! grep -q 'Candidate: [^(]' <<< "$policy"; then
			printf '%s\n' "$package"
		fi
	done
}

sources=/etc/apt/sources.list.d/ubuntu.sources
if [[ ! -s "$sources" ]]; then
	sources=$(mktemp --suffix=.sources)
	trap 'rm -f "$sources"' EXIT
	codename=$(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release)
	echo "::warning::Using the Ubuntu archive for $codename"
	cat > "$sources" <<-EOF
		Types: deb
		URIs: http://archive.ubuntu.com/ubuntu/
		Suites: $codename $codename-updates $codename-backports
		Components: main restricted universe multiverse
		Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

		Types: deb
		URIs: http://security.ubuntu.com/ubuntu/
		Suites: $codename-security
		Components: main restricted universe multiverse
		Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
	EOF
fi
apt_options=(-o "Dir::Etc::sourcelist=$sources" -o Dir::Etc::sourceparts=-)

attempts=4
for attempt in $(seq 1 "$attempts"); do
	if sudo apt-get "${apt_options[@]}" update -o Acquire::Retries=3 --error-on=any; then
		absent=$(missing)
		[[ -z "$absent" ]] && break
		echo "::warning::The package index has no candidate for: $(tr '\n' ' ' <<< "$absent")"
	fi
	if ((attempt == attempts)); then
		echo "::error::The package index stayed incomplete after $attempts attempts; configured sources:"
		cat "$sources"
		exit 1
	fi
	sleep $((attempt * 15))
done

sudo apt-get "${apt_options[@]}" install -y -o Acquire::Retries=3 "${packages[@]}"
dpkg-query -W "${packages[@]}"
