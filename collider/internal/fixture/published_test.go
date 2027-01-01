package fixture

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/environmenttest"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkrepo"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkresolve"
)

// TestPublishedSDK resolves a public version as SwiftPM does for anyone. An
// empty package, with SwiftPM state of its own, selects the version from the
// public URL, which loads its manifest and downloads the binaries the
// manifest names for this host against their checksums. The lockfile must
// hold that version at the commit the publisher named. Nothing is built:
// the version's tag starts the samples, which build and run applications.
func TestPublishedSDK(t *testing.T) {
	version, commit := os.Getenv("BITMEADOW_SDK_VERSION"), os.Getenv("BITMEADOW_SDK_COMMIT")
	if version == "" {
		t.Skip("requires a published SDK version and the commit it names")
	}
	if !regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+(-[0-9a-z-]+\.[0-9]+)?$`).MatchString(version) {
		t.Fatal("invalid SDK version")
	}
	if !regexp.MustCompile(`^[0-9a-f]{40}$`).MatchString(commit) {
		t.Fatal("invalid SDK commit")
	}
	state := t.TempDir()
	dir := filepath.Join(state, "consumer")
	if err := os.Mkdir(dir, 0755); err != nil {
		t.Fatal(err)
	}
	// Read back exactly the version just published, including previews.
	// This manifest never participates in pre-publication qualification.
	manifest := `// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "Readback", dependencies: [
    .package(url: "https://github.com/` + sdkformat.Repository + `", exact: "` + version + `")
])
`
	if err := os.WriteFile(filepath.Join(dir, "Package.swift"), []byte(manifest), 0644); err != nil {
		t.Fatal(err)
	}
	swift := func(args ...string) {
		t.Helper()
		cmd := isolatedSwift(t, state, dir, "package", args...)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatalf("swift package %v: %v", args, err)
		}
	}
	swift("resolve")
	pin, err := sdkresolve.Pinned(dir)
	if err != nil {
		t.Fatal(err)
	}
	if pin.Version != version || pin.Revision != commit {
		t.Fatalf("Package.resolved pins bitmeadow-sdk as %+v, want %s at %s", pin, version, commit)
	}
	// The version's own descriptors name what the Bitmeadow CLI downloads.
	descriptors, err := filepath.Glob(filepath.Join(sdkresolve.Checkout(state), "Bitmeadow*.json"))
	if err != nil {
		t.Fatal(err)
	}
	for _, descriptor := range descriptors {
		data, err := os.ReadFile(descriptor)
		if err != nil {
			t.Fatal(err)
		}
		var named struct{ Asset string }
		if err := json.Unmarshal(data, &named); err != nil || named.Asset == "" || named.Asset != filepath.Base(named.Asset) {
			t.Fatalf("%s names no download: %v", filepath.Base(descriptor), err)
		}
		name := named.Asset
		asset := filepath.Join(state, name)
		url := "https://github.com/" + sdkformat.Repository + "/releases/download/" + version + "/" + name
		cmd := exec.CommandContext(t.Context(), "curl", "--fail", "--silent", "--show-error", "--location",
			"--proto", "=https", "--retry", "3", "--output", asset, url)
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("download public %s: %v: %s", name, err, output)
		}
		if err := sdkresolve.Installs(t.Context(), sdkresolve.Checkout(state), filepath.Base(descriptor), asset, state, pin); err != nil {
			t.Fatal(err)
		}
	}
}

// isolatedSwift is a SwiftPM command in dir whose build, cache, security and
// configuration directories are all under state, so it resolves as a
// machine that has never seen the SDK does.
func isolatedSwift(t *testing.T, state, dir, op string, args ...string) *exec.Cmd {
	opts := append([]string{op}, sdkrepo.SwiftPMPaths(state)...)
	cmd := stockSwift(t, append(opts, args...)...)
	cmd.Dir = dir
	return cmd
}

// stockSwift is the swift an application developer's build starts. On
// macOS that is the selected Xcode's. On Linux it is the stock toolchain of
// the Swift tree, first on the path as an installation puts its own, with
// the host's own packages beneath: no host installs another.
func stockSwift(t *testing.T, args ...string) *exec.Cmd {
	t.Helper()
	if runtime.GOOS != "linux" {
		return exec.CommandContext(t.Context(), "swift", args...)
	}
	bin := filepath.Join(environmenttest.Provisioned(t, linuxroot.Swift), "usr", "bin")
	cmd := exec.CommandContext(t.Context(), filepath.Join(bin, "swift"), args...)
	cmd.Env = append(os.Environ(), "PATH="+bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	return cmd
}
