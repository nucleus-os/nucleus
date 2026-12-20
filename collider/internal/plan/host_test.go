package plan

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestPackageDeclarations(t *testing.T) {
	for _, test := range []struct {
		declared, observed string
		match              bool
	}{
		{"2.43", "2.43-2ubuntu2.8", true},
		{"2.43", "2.44-1", false},
		{"1:21.1.8-6ubuntu1", "1:21.1.8-6ubuntu1", true},
		{"1:21.1.8-6ubuntu1", "1:21.1.8-6ubuntu2", false},
		{"2.43", "not installed", false},
		{"1:1.3.dfsg+really1.3.1", "1:1.3.dfsg+really1.3.1-1ubuntu3.2", true},
		{"26.2.4", "26.2.4-1ubuntu1~26.04.1", true},
	} {
		if got := matches(test.declared, test.observed); got != test.match {
			t.Errorf("declared %s, installed %s: match %v, want %v", test.declared, test.observed, got, test.match)
		}
	}
}

func TestInstalledPackageAcrossArchitectures(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows has no Debian packages")
	}
	bin := t.TempDir()
	// The fake dpkg-query prints what dpkg reports for each package name.
	script := `#!/bin/sh
for name; do :; done
case "$name" in
mesa-vulkan-drivers) echo 'ii 26.2.4-1ubuntu1'; echo 'ii 26.2.4-1ubuntu1' ;;
libgbm1) echo 'ii 26.2.4-1ubuntu1'; echo 'ii 26.2.3-1' ;;
lld-21) echo 'rc 1:21.1.8-6ubuntu1' ;;
*) exit 1 ;;
esac
`
	if err := os.WriteFile(filepath.Join(bin, "dpkg-query"), []byte(script), 0755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin)
	ctx := context.Background()
	for _, test := range []struct {
		name, version string
		installed     bool
	}{
		// Both architectures share one version: it is the package's.
		{"mesa-vulkan-drivers", "26.2.4-1ubuntu1", true},
		// Architectures that disagree report both, which match nothing.
		{"libgbm1", "26.2.4-1ubuntu1, 26.2.3-1", true},
		// A removed package whose configuration remains is not installed.
		{"lld-21", "", false},
		{"absent", "", false},
	} {
		if version, installed := InstalledPackage(ctx, test.name); version != test.version || installed != test.installed {
			t.Errorf("InstalledPackage(%s) = %q, %v; want %q, %v", test.name, version, installed, test.version, test.installed)
		}
	}
	if matches("26.2.4", "26.2.4-1ubuntu1, 26.2.3-1") {
		t.Error("versions that disagree across architectures matched a declaration")
	}
}
