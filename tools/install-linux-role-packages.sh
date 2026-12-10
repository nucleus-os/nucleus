#!/usr/bin/env bash
# Install the Linux role's declared packages, and bubblewrap for the build
# sandbox, on a CI runner.
#
# A runner's package index can come up incomplete: apt-get update has been
# seen to read only the runner's extra repositories, with no Ubuntu archive
# configured at all, so every declared package was missing. The update here
# fails on any fetch error, every package must have a candidate before the
# install starts, and a missing Ubuntu archive is added for the runner's
# release; an incomplete index is fetched again with backoff.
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
		policy=$(apt-cache policy "$package" 2>/dev/null)
		if ! grep -q 'Candidate: [^(]' <<< "$policy"; then
			printf '%s\n' "$package"
		fi
	done
}

# Configure the Ubuntu archive for this release when no source names it.
ensure_ubuntu_archive() {
	if grep -Rqs -e 'archive\.ubuntu\.com' -e 'ports\.ubuntu\.com' \
		/etc/apt/sources.list /etc/apt/sources.list.d/; then
		return
	fi
	local codename
	codename=$(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release)
	echo "::warning::No Ubuntu archive is configured; adding it for $codename"
	sudo tee /etc/apt/sources.list.d/ubuntu-archive.sources > /dev/null <<-EOF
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
}

attempts=4
for attempt in $(seq 1 "$attempts"); do
	if sudo apt-get update -o Acquire::Retries=3 --error-on=any; then
		absent=$(missing)
		[[ -z "$absent" ]] && break
		echo "::warning::The package index has no candidate for: $(tr '\n' ' ' <<< "$absent")"
	fi
	if ((attempt == attempts)); then
		echo "::error::The package index stayed incomplete after $attempts attempts; configured sources:"
		grep -RHs -e '^deb ' -e '^URIs:' -e '^Suites:' /etc/apt/sources.list /etc/apt/sources.list.d/ || true
		exit 1
	fi
	ensure_ubuntu_archive
	sleep $((attempt * 15))
done

sudo apt-get install -y -o Acquire::Retries=3 "${packages[@]}"
dpkg-query -W "${packages[@]}"
