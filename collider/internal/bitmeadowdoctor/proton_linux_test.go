//go:build amd64

package bitmeadowdoctor

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestProtonInstallRequiresProjectAndLicense(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("XDG_CACHE_HOME", filepath.Join(dir, "cache"))
	t.Setenv("PATH", dir)
	t.Setenv("XWIN_ACCEPT_LICENSE", "")
	t.Setenv("BITMEADOW_WINDOWS_ROOT", "")
	t.Setenv("BITMEADOW_PROTON_ROOT", "")
	t.Setenv("BITMEADOW_TEST_DRM_RENDER_NODE", "invalid")
	for _, name := range []string{"swift", "swiftc", "lld-link"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("#!/bin/sh\necho 'Swift version 6.4.4 (fixture)'\n"), 0700); err != nil {
			t.Fatal(err)
		}
	}
	check := func(install bool, sdk, tools string) {
		t.Helper()
		report := Proton(t.Context(), dir, install)
		problems := map[string]string{}
		for _, check := range report.Checks {
			problems[check.Name] = check.Problem
		}
		if report.Ready || problems["swift"] != "" || !strings.Contains(problems["sdk"], sdk) ||
			!strings.Contains(problems["gpu"], "BITMEADOW_TEST_DRM_RENDER_NODE") || !strings.Contains(problems["sandbox"], "bubblewrap") ||
			!strings.Contains(problems["toolchain"], tools) || !strings.Contains(problems["proton"], "--yes") {
			t.Fatalf("unexpected prerequisites: %+v", report)
		}
		if _, err := os.Stat(filepath.Join(dir, "cache", "bitmeadow-windows")); !os.IsNotExist(err) {
			t.Fatalf("provisioned before authorization: %v", err)
		}
	}
	check(true, "resolve", "--yes")
	lock := `{"pins":[{"identity":"bitmeadow-sdk","kind":"remoteSourceControl","location":"https://github.com/bitmeadowhq/bitmeadow-sdk","state":{"version":"0.0.5","revision":"0123456789abcdef0123456789abcdef01234567"}}]}`
	if err := os.WriteFile(filepath.Join(dir, "Package.resolved"), []byte(lock), 0600); err != nil {
		t.Fatal(err)
	}
	check(false, "", "--yes")
	check(true, "", "XWIN_ACCEPT_LICENSE=1")
}
