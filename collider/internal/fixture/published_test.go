package fixture

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/environmenttest"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
)

// TestPublishedSDK resolves a public version as an application does. A fresh
// copy of the consumer, with SwiftPM state of its own, selects the version
// from the public URL, which loads its manifest and downloads the binaries
// the manifest names for this host against their checksums. The lockfile
// must hold that version at the commit the publisher named. Nothing is
// built: the candidate built and ran this tree, with these downloads, before
// the version named it.
func TestPublishedSDK(t *testing.T) {
	version, commit := os.Getenv("NUCLEUS_SDK_VERSION"), os.Getenv("NUCLEUS_SDK_COMMIT")
	if version == "" {
		t.Skip("requires a published SDK version and the commit it names")
	}
	if !regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`).MatchString(version) {
		t.Fatal("invalid SDK version")
	}
	if !regexp.MustCompile(`^[0-9a-f]{40}$`).MatchString(commit) {
		t.Fatal("invalid SDK commit")
	}
	source, err := filepath.Abs(filepath.Join("../../..", consumer))
	if err != nil {
		t.Fatal(err)
	}
	state := t.TempDir()
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(source)); err != nil {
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
	// SwiftPM requires the dependency to exist in this fresh workspace
	// before it can select a specific version by identity.
	swift("resolve")
	swift("resolve", "nucleus-sdk", "--version", version)
	if pin := resolvedSDK(t, dir); pin.Version != version || pin.Revision != commit {
		t.Fatalf("Package.resolved pins nucleus-sdk as %+v, want %s at %s", pin, version, commit)
	}
}

// TestPublishedPlatformSDK resolves one platform's published package as an
// application for that platform pins it, by revision, in a fresh copy of the
// consumer. On a host of that platform the lockfile must hold the revision
// and no version, and the clients must build and run. On any other host the
// package must say which platform it supports.
func TestPublishedPlatformSDK(t *testing.T) {
	revision, target := os.Getenv("NUCLEUS_SDK_REVISION"), os.Getenv("NUCLEUS_SDK_TARGET")
	if revision == "" {
		t.Skip("requires a published platform package revision")
	}
	if !regexp.MustCompile(`^[0-9a-f]{40}$`).MatchString(revision) {
		t.Fatal("invalid SDK revision")
	}
	platform, known := map[string]struct{ goos, name string }{
		"linux-x86_64": {"linux", "Linux"}, "macos-arm64": {"darwin", "macOS"},
	}[target]
	if !known {
		t.Fatalf("no platform package is published for %q", target)
	}
	source, err := filepath.Abs(filepath.Join("../../..", consumer))
	if err != nil {
		t.Fatal(err)
	}
	state := t.TempDir()
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(source)); err != nil {
		t.Fatal(err)
	}
	manifest := filepath.Join(dir, "Package.swift")
	data, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	versioned := `.package(url: "` + sdkURL + `", from: "0.1.0")`
	if strings.Count(string(data), versioned) != 1 {
		t.Fatalf("the consumer does not declare %s once", versioned)
	}
	pinned := `.package(url: "` + sdkURL + `", revision: "` + revision + `")`
	if err := os.WriteFile(manifest, []byte(strings.Replace(string(data), versioned, pinned, 1)), 0644); err != nil {
		t.Fatal(err)
	}
	command := func(op string, args ...string) *exec.Cmd {
		return isolatedSwift(t, state, dir, op, args...)
	}
	swift := func(op string, args ...string) ([]byte, error) {
		out, err := command(op, args...).CombinedOutput()
		os.Stdout.Write(out)
		return out, err
	}
	if runtime.GOOS != platform.goos {
		want := "This Nucleus SDK supports " + platform.name
		if out, err := swift("package", "resolve"); err == nil || !strings.Contains(string(out), want) {
			t.Fatalf("resolving the %s package here did not say %q: %v", target, want, err)
		}
		return
	}
	if _, err := swift("package", "resolve"); err != nil {
		t.Fatalf("swift package resolve: %v", err)
	}
	if pin := resolvedSDK(t, dir); pin != (sdkPin{Revision: revision}) {
		t.Fatalf("Package.resolved pins nucleus-sdk as %+v, want the revision %s alone", pin, revision)
	}
	buildAndRunClients(t, command)
}

// buildAndRunClients builds the resolved consumer as its lockfile pins it,
// runs this host's headless clients and returns the directory that holds
// them.
func buildAndRunClients(t *testing.T, command func(op string, args ...string) *exec.Cmd) string {
	t.Helper()
	build := command("build", "--disable-automatic-resolution")
	build.Stdout, build.Stderr = os.Stdout, os.Stderr
	if err := build.Run(); err != nil {
		t.Fatalf("swift build: %v", err)
	}
	located := command("build", "--show-bin-path", "--disable-automatic-resolution")
	located.Stderr = os.Stderr
	out, err := located.Output()
	if err != nil {
		t.Fatal(err)
	}
	bin := strings.TrimSpace(string(out))
	clients := []string{"GPUConsumer", "FoundationConsumer"}
	if runtime.GOOS == "linux" {
		clients = append(clients, "DesktopConsumer")
	}
	for _, name := range clients {
		runClient(t, bin, name)
	}
	return bin
}

// runClient runs one built client beside the frameworks it loads.
func runClient(t *testing.T, bin, name string) {
	t.Helper()
	cmd := exec.CommandContext(t.Context(), filepath.Join(bin, name))
	cmd.Dir, cmd.Stdout, cmd.Stderr = bin, os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		t.Fatalf("%s: %v", name, err)
	}
}

// An sdkPin is how a lockfile holds the SDK: a version at the revision its
// tag names, or a revision alone.
type sdkPin struct{ Revision, Version, Branch string }

// resolvedSDK reads how the lockfile of the consumer in dir holds the SDK.
func resolvedSDK(t *testing.T, dir string) sdkPin {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(dir, "Package.resolved"))
	if err != nil {
		t.Fatal(err)
	}
	var lock struct {
		Pins []struct {
			Identity string
			State    sdkPin
		}
	}
	if err := json.Unmarshal(data, &lock); err != nil {
		t.Fatal(err)
	}
	for _, pin := range lock.Pins {
		if pin.Identity == "nucleus-sdk" {
			return pin.State
		}
	}
	t.Fatal("Package.resolved pins no nucleus-sdk")
	return sdkPin{}
}

// isolatedSwift is a SwiftPM command in dir whose build, cache, security and
// configuration directories are all under state, so it resolves as a
// machine that has never seen the SDK does.
func isolatedSwift(t *testing.T, state, dir, op string, args ...string) *exec.Cmd {
	opts := []string{op, "--scratch-path", filepath.Join(state, "build"), "--cache-path", filepath.Join(state, "cache"), "--security-path", filepath.Join(state, "security"), "--config-path", filepath.Join(state, "config")}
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
