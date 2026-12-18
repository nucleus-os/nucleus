#!/usr/bin/env bash
# Prepare the hosted image's own packages for the Linux role once: bubblewrap,
# which every build's root starts under, and the packages the role declares
# for the programs it starts on the host itself. What a build reads is its
# root's pinned trees, never these. Each disposable runner activates exactly
# those packages locally so dpkg, triggers and systemd see a normal
# installation.
#
# Use the runner's Ubuntu mirror for every operation. Extra feeds on the
# hosted image can fail independently and supply none of the role inputs.
# If the image lacks its Ubuntu sources, use the signed archive directly.
set -euo pipefail

mode=${1:?usage: install-linux-role-packages.sh prepare|activate DIRECTORY}
directory=${2:?missing role directory}
roles=collider/roles.json
mapfile -t packages < <(jq -er '."linux-x86_64".packages | keys[]' "$roles")
(( ${#packages[@]} > 0 ))
packages+=(bubblewrap)
export LC_ALL=C

if [[ "$mode" == activate ]]; then
	(
		cd "$directory"
		# Recompute the entire set, including the base image, so neither
		# extra packages nor an incomplete restore can enter apt.
		[[ $(<image) == "${ImageVersion:?}" ]]
		sha256sum -- *.deb image | diff -u SHA256SUMS -
	)
	# --no-download drops the absolute paths of local debs in APT 3.
	# Keep its local file transport, disable feeds and isolate networking.
	empty=$(mktemp -d)
	sudo unshare --net apt-get -o Dir::Etc::sourcelist=/dev/null \
		-o Dir::Etc::sourceparts="$empty" install -y "$directory"/*.deb
	rmdir "$empty"
	dpkg-query -W "${packages[@]}"
	exit
fi
[[ "$mode" == prepare ]]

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

mkdir -p "$directory"
archives=$(mktemp -d)
chmod 755 "$archives"
sudo apt-get "${apt_options[@]}" install -y --download-only -o Acquire::Retries=3 \
	-o Dir::Cache::archives="$archives" "${packages[@]}"
mv "$archives"/*.deb "$directory/"
cd "$directory"
printf '%s\n' "${ImageVersion:?}" > image
sha256sum -- *.deb image > SHA256SUMS
