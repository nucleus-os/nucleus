package role

import (
	"context"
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

func TestAndroidNDKPrefersTheDeclaredRevision(t *testing.T) {
	var baseline Baseline
	baseline.Linux.AndroidNDK = "30.0.16248370"
	ndk := func(root, revision string) {
		writeFile(t, filepath.Join(root, "source.properties"), "Pkg.Desc = Android NDK\nPkg.Revision = "+revision+"\n", 0644)
	}
	expect := func(root, revision string) {
		t.Helper()
		if found, observed, err := baseline.AndroidNDK(); err != nil || found != root || observed != revision {
			t.Fatalf("AndroidNDK() = %q, %q, %v; want %q, %q", found, observed, err, root, revision)
		}
	}
	latest, sdk := t.TempDir(), t.TempDir()
	t.Setenv("ANDROID_SDK_ROOT", "")
	t.Setenv("ANDROID_HOME", "")
	t.Setenv("ANDROID_NDK_LATEST_HOME", "")
	if _, _, err := baseline.AndroidNDK(); err == nil {
		t.Fatal("a host with no NDK reported one")
	}

	t.Setenv("ANDROID_NDK_LATEST_HOME", latest)
	ndk(latest, "30.0.16248370")
	expect(latest, "30.0.16248370")

	// Without the declared revision there, the SDK manager's is preferred;
	// without it anywhere, the first NDK found is reported as it is.
	ndk(latest, "29.0.14206865")
	expect(latest, "29.0.14206865")
	t.Setenv("ANDROID_HOME", sdk)
	installed := filepath.Join(sdk, "ndk", "30.0.16248370")
	ndk(installed, "30.0.16248370")
	expect(installed, "30.0.16248370")
}

func TestLinuxSwiftReportsTheInstalledArchive(t *testing.T) {
	prefix, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	swift := filepath.Join(prefix, "usr", "bin", "swift")
	writeFile(t, swift, "#!/bin/sh\necho 'Swift version 6.4.3 (swift-6.4.3-RELEASE)'\necho 'Target: x86_64-unknown-linux-gnu'\n", 0755)
	t.Setenv("PATH", filepath.Dir(swift))
	ctx := context.Background()
	if found, identity, err := LinuxSwift(ctx); err != nil || found != swift || identity != "unpinned Swift version 6.4.3 (swift-6.4.3-RELEASE)" {
		t.Fatalf("LinuxSwift() = %q, %q, %v for a toolchain without the installer's receipt", found, identity, err)
	}
	writeFile(t, filepath.Join(prefix, SwiftToolchainReceipt), strings.Repeat("a", 64)+"\n", 0644)
	if _, identity, err := LinuxSwift(ctx); err != nil || identity != "swift.org "+strings.Repeat("a", 64) {
		t.Fatalf("LinuxSwift() identity = %q, %v; want the receipt's archive", identity, err)
	}
	baseline := Baseline{SwiftLinux: strings.Repeat("a", 64)}
	if declared, _ := baseline.Swift(Linux); declared != "swift.org "+strings.Repeat("a", 64) {
		t.Fatalf("the declared identity %q has another form than the observed one", declared)
	}
}
