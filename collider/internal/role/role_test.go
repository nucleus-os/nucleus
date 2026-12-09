package role

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writeFile(t *testing.T, path, body string, mode os.FileMode) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(body), mode); err != nil {
		t.Fatal(err)
	}
}

func TestAndroidNDKFindsTheDeclaredRevision(t *testing.T) {
	var baseline Baseline
	baseline.Linux.AndroidNDK = "30.0.16248370"
	ndk := func(root, revision string) {
		writeFile(t, filepath.Join(root, "source.properties"), "Pkg.Desc = Android NDK\nPkg.Revision = "+revision+"\n", 0644)
	}
	latest, sdk := t.TempDir(), t.TempDir()
	t.Setenv("ANDROID_SDK_ROOT", "")

	t.Setenv("ANDROID_NDK_LATEST_HOME", latest)
	t.Setenv("ANDROID_HOME", "")
	ndk(latest, "30.0.16248370")
	if found, err := baseline.AndroidNDK(); err != nil || found != latest {
		t.Fatalf("AndroidNDK() = %q, %v; want ANDROID_NDK_LATEST_HOME's %q", found, err, latest)
	}

	// Another revision there gives way to the SDK manager's installation.
	ndk(latest, "29.0.14206865")
	if _, err := baseline.AndroidNDK(); err == nil || !strings.Contains(err.Error(), "29.0.14206865") {
		t.Fatalf("a different NDK revision was accepted: %v", err)
	}
	t.Setenv("ANDROID_HOME", sdk)
	installed := filepath.Join(sdk, "ndk", "30.0.16248370")
	ndk(installed, "30.0.16248370")
	if found, err := baseline.AndroidNDK(); err != nil || found != installed {
		t.Fatalf("AndroidNDK() = %q, %v; want the SDK's %q", found, err, installed)
	}

	t.Setenv("ANDROID_NDK_LATEST_HOME", "")
	t.Setenv("ANDROID_HOME", "")
	if _, err := baseline.AndroidNDK(); err == nil {
		t.Fatal("a host with no NDK was accepted")
	}
}

func TestLinuxSwiftRequiresTheDeclaredArchive(t *testing.T) {
	baseline := Baseline{SwiftLinux: strings.Repeat("a", 64)}
	prefix, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(prefix, "usr", "bin", "swift"), "#!/bin/sh\n", 0755)
	t.Setenv("PATH", filepath.Join(prefix, "usr", "bin"))
	if _, err := baseline.LinuxSwift(); err == nil {
		t.Fatal("a toolchain without the installer's receipt was accepted")
	}
	writeFile(t, filepath.Join(prefix, SwiftToolchainReceipt), strings.Repeat("b", 64)+"\n", 0644)
	if _, err := baseline.LinuxSwift(); err == nil {
		t.Fatal("another toolchain archive was accepted")
	}
	writeFile(t, filepath.Join(prefix, SwiftToolchainReceipt), strings.Repeat("a", 64)+"\n", 0644)
	if swift, err := baseline.LinuxSwift(); err != nil || swift != filepath.Join(prefix, "usr", "bin", "swift") {
		t.Fatalf("LinuxSwift() = %q, %v", swift, err)
	}
}
