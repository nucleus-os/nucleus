package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
)

// shim is the `collider` command setup installs on PATH. It holds no
// behavior of its own: it finds the checkout at or above the working
// directory and runs that checkout's launcher, so every clone supplies its
// own Collider.
const shim = `#!/usr/bin/env bash
# The collider command, installed by collider setup --install. It runs the
# launcher of the Nucleus checkout at or above the working directory.
set -euo pipefail
dir="$PWD"
while [[ "$dir" != / ]]; do
  if [[ -x "$dir/tools/collider" && -f "$dir/collider/go.mod" ]]; then
    exec "$dir/tools/collider" "$@"
  fi
  dir="$(dirname "$dir")"
done
echo "collider: not inside a Nucleus checkout (none at or above $PWD)" >&2
exit 1
`

// shimPath is where setup installs the shim.
func shimPath() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".local", "bin", "collider"), nil
}

// shimState reports whether the shim is installed and is what PATH runs.
func shimState() (string, bool, error) {
	path, err := shimPath()
	if err != nil {
		return "", false, err
	}
	installed, err := os.ReadFile(path)
	switch {
	case os.IsNotExist(err):
		return "missing", false, nil
	case err != nil:
		return "", false, err
	case !bytes.Equal(installed, []byte(shim)):
		return "outdated", false, nil
	}
	found, err := exec.LookPath("collider")
	if err != nil {
		return "not on PATH", false, nil
	}
	if resolved, _ := filepath.EvalSymlinks(found); resolved != path && found != path {
		return "shadowed by " + found, false, nil
	}
	return "installed", true, nil
}

func installShim() error {
	path, err := shimPath()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	staged := path + ".next"
	if err := os.WriteFile(staged, []byte(shim), 0o755); err != nil {
		return err
	}
	return os.Rename(staged, path)
}
