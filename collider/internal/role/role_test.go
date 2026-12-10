package role

import (
	"context"
	"os"
	"path/filepath"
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

func TestLinuxToolchainFollowsTheSwiftOnPath(t *testing.T) {
	root := t.TempDir()
	toolchain := filepath.Join(root, "toolchains", "6.4.3", "usr")
	// A version manager's proxy on PATH runs the toolchain it selects, which
	// lives elsewhere.
	proxy := func(info string) {
		t.Helper()
		bin := t.TempDir()
		writeFile(t, filepath.Join(bin, "swift"), "#!/bin/sh\n[ \"$1\" = -print-target-info ] || exit 1\necho '"+info+"'\n", 0755)
		t.Setenv("PATH", bin)
	}
	ctx := context.Background()
	proxy(`{"compilerVersion": "Swift version 6.4.3 (swift-6.4.3-RELEASE)", "swiftCompilerTag": "swift-6.4.3-RELEASE",
		"paths": {"runtimeResourcePath": "` + filepath.Join(toolchain, "lib", "swift") + `"}}`)
	found, err := FindLinuxToolchain(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if found.Bin != filepath.Join(toolchain, "bin") || found.Swift() != filepath.Join(toolchain, "bin", "swift") || found.Usr() != toolchain {
		t.Fatalf("FindLinuxToolchain() = %+v; want the toolchain under %s, not the proxy", found, toolchain)
	}
	baseline := Baseline{SwiftLinux: "swift-6.4.3-RELEASE"}
	if declared, _ := baseline.Swift(Linux); declared != found.Release {
		t.Fatalf("the declared identity %q has another form than the observed %q", declared, found.Release)
	}

	// A compiler that names no release is identified by its whole version.
	proxy(`{"compilerVersion": "Swift version 6.5-dev (LLVM abc, Swift def)",
		"paths": {"runtimeResourcePath": "` + filepath.Join(toolchain, "lib", "swift") + `"}}`)
	if found, err := FindLinuxToolchain(ctx); err != nil || found.Release != "Swift version 6.5-dev (LLVM abc, Swift def)" {
		t.Fatalf("FindLinuxToolchain() = %+v, %v; want the whole version for a development build", found, err)
	}

	proxy(`{"compilerVersion": "Swift version 6.4.3 (swift-6.4.3-RELEASE)", "paths": {"runtimeResourcePath": "/opt/elsewhere"}}`)
	if _, err := FindLinuxToolchain(ctx); err == nil {
		t.Fatal("FindLinuxToolchain() accepted runtime resources outside a toolchain's usr/lib/swift")
	}
}
