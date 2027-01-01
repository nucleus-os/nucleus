package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

// shellShim is the `collider` command setup installs on PATH. It holds no
// behavior of its own: it finds the checkout at or above the working
// directory and runs that checkout's launcher, so every clone supplies its
// own Collider.
const shellShim = `#!/usr/bin/env bash
# The collider command, installed by collider setup --install. It runs the
# launcher of the Bitmeadow checkout at or above the working directory.
set -euo pipefail
dir="$PWD"
while [[ "$dir" != / ]]; do
  if [[ -x "$dir/tools/collider" && -f "$dir/collider/go.mod" ]]; then
    exec "$dir/tools/collider" "$@"
  fi
  dir="$(dirname "$dir")"
done
echo "collider: not inside a Bitmeadow checkout (none at or above $PWD)" >&2
exit 1
`

// windowsShim is the same for Windows' command interpreter, which any of its
// shells starts by the name collider.
const windowsShim = `@echo off
rem The collider command, installed by collider setup --install. It runs the
rem launcher of the Bitmeadow checkout at or above the working directory.
setlocal
set "dir=%CD%"
:search
if exist "%dir%\tools\collider.ps1" if exist "%dir%\collider\go.mod" goto found
for %%I in ("%dir%\..") do set "parent=%%~fI"
if "%parent%"=="%dir%" goto missing
set "dir=%parent%"
goto search
:found
powershell -NoProfile -ExecutionPolicy Bypass -File "%dir%\tools\collider.ps1" %*
exit /b %ERRORLEVEL%
:missing
echo collider: not inside a Bitmeadow checkout (none at or above %CD%) 1>&2
exit /b 1
`

// shim returns this host's shim and the name it is installed under.
func shim() (name string, text []byte) {
	if runtime.GOOS == "windows" {
		// The interpreter finds a label reliably only among lines that
		// end as Windows ends them.
		return "collider.cmd", []byte(strings.ReplaceAll(windowsShim, "\n", "\r\n"))
	}
	return "collider", []byte(shellShim)
}

// shimPath is where setup installs the shim.
func shimPath() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	name, _ := shim()
	return filepath.Join(home, ".local", "bin", name), nil
}

// shimState reports whether the shim is installed and is what PATH runs.
func shimState() (string, bool, error) {
	path, err := shimPath()
	if err != nil {
		return "", false, err
	}
	_, text := shim()
	installed, err := os.ReadFile(path)
	switch {
	case os.IsNotExist(err):
		return "missing", false, nil
	case err != nil:
		return "", false, err
	case !bytes.Equal(installed, text):
		return "outdated", false, nil
	}
	found, err := exec.LookPath("collider")
	if err != nil {
		return "not on PATH", false, nil
	}
	first, err := os.Stat(found)
	if err != nil {
		return "", false, err
	}
	if own, err := os.Stat(path); err != nil {
		return "", false, err
	} else if !os.SameFile(first, own) {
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
	_, text := shim()
	staged := path + ".next"
	if err := os.WriteFile(staged, text, 0o755); err != nil {
		return err
	}
	return os.Rename(staged, path)
}
