package fixture

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/environmenttest"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
)

// TestPublishedSDK verifies public resolution independently of the staged
// sdk.consumer tasks. No checkout of an external application is required.
func TestPublishedSDK(t *testing.T) {
	version := os.Getenv("NUCLEUS_SDK_VERSION")
	if version == "" {
		t.Skip("requires a published SDK version")
	}
	if !regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`).MatchString(version) {
		t.Fatal("invalid SDK version")
	}
	source, err := filepath.Abs(filepath.Join("../../..", consumer))
	if err != nil {
		t.Fatal(err)
	}
	probes := []string{"GPUConsumer", "FoundationConsumer"}
	saved := t.TempDir()
	var previous string
	if runtime.GOOS == "darwin" {
		previous = binaryBaseline(t, version)
		// The subtest removes its entire build, including the original
		// frameworks. Only the two linked executables survive.
		if !t.Run("baseline", func(t *testing.T) {
			bin := buildPublishedClient(t, source, previous, probes...)
			for _, probe := range probes {
				if err := os.Rename(filepath.Join(bin, probe), filepath.Join(saved, probe)); err != nil {
					t.Fatal(err)
				}
			}
		}) {
			return
		}
	}
	bin := buildPublishedClient(t, source, version)
	run := func(name string) {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), filepath.Join(bin, name))
		cmd.Dir, cmd.Stdout, cmd.Stderr = bin, os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
	}
	for _, probe := range probes {
		run(probe)
		if previous != "" {
			name := "linked-" + probe
			if err := os.Rename(filepath.Join(saved, probe), filepath.Join(bin, name)); err != nil {
				t.Fatal(err)
			}
			t.Logf("running unchanged %s linked with %s beside %s frameworks", probe, previous, version)
			run(name)
		}
	}
	if runtime.GOOS == "linux" {
		run("DesktopConsumer")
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
	checkSDKRevision(t, dir, revision)
	buildAndRunClients(t, command)
}

// buildAndRunClients builds the resolved consumer as its lockfile pins it
// and runs this host's headless clients.
func buildAndRunClients(t *testing.T, command func(op string, args ...string) *exec.Cmd) {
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
		cmd := exec.CommandContext(t.Context(), filepath.Join(bin, name))
		cmd.Dir, cmd.Stdout, cmd.Stderr = bin, os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
	}
}

// checkSDKRevision requires the lockfile to pin the SDK to a revision alone.
func checkSDKRevision(t *testing.T, dir, want string) {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(dir, "Package.resolved"))
	if err != nil {
		t.Fatal(err)
	}
	var lock struct {
		Pins []struct {
			Identity string
			State    struct{ Revision, Version, Branch string }
		}
	}
	if err := json.Unmarshal(data, &lock); err != nil {
		t.Fatal(err)
	}
	for _, pin := range lock.Pins {
		if pin.Identity == "nucleus-sdk" {
			if pin.State.Revision != want || pin.State.Version != "" || pin.State.Branch != "" {
				t.Fatalf("Package.resolved pins nucleus-sdk as %+v, want the revision %s alone", pin.State, want)
			}
			return
		}
	}
	t.Fatal("Package.resolved pins no nucleus-sdk")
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

func buildPublishedClient(t *testing.T, source, version string, products ...string) string {
	t.Helper()
	state := t.TempDir()
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(source)); err != nil {
		t.Fatal(err)
	}
	command := func(op string, args ...string) *exec.Cmd {
		cmd := isolatedSwift(t, state, dir, op, args...)
		cmd.Stderr = os.Stderr
		return cmd
	}
	swift := func(op string, args ...string) {
		t.Helper()
		cmd := command(op, args...)
		cmd.Stdout = os.Stdout
		if err := cmd.Run(); err != nil {
			t.Fatalf("swift %s %v: %v", op, args, err)
		}
	}
	// SwiftPM requires the dependency to exist in this fresh workspace
	// before it can select a specific version by identity.
	swift("package", "resolve")
	swift("package", "resolve", "nucleus-sdk", "--version", version)
	checkSDKVersion(t, dir, version)
	// Only the two executable probes must compile with the preceding SDK.
	// The current client also exercises APIs introduced in this release.
	if len(products) == 0 {
		swift("build", "--disable-automatic-resolution")
	}
	for _, product := range products {
		swift("build", "--disable-automatic-resolution", "--product", product)
	}
	out, err := command("build", "--show-bin-path", "--disable-automatic-resolution").Output()
	if err != nil {
		t.Fatal(err)
	}
	return strings.TrimSpace(string(out))
}

// Protected publication advances 0.N.0 one minor at a time. 0.7.0 was
// source-only, so the first binary release exercises a same-tag control.
func binaryBaseline(t *testing.T, version string) string {
	t.Helper()
	parts := strings.Split(version, ".")
	if len(parts) != 3 {
		t.Fatalf("invalid SDK version %s", version)
	}
	minor, err := strconv.Atoi(parts[1])
	if err != nil || parts[0] != "0" || parts[2] != "0" || minor < 8 {
		t.Fatalf("no macOS binary baseline policy for %s", version)
	}
	return fmt.Sprintf("0.%d.0", max(8, minor-1))
}

func TestBinaryBaseline(t *testing.T) {
	for version, want := range map[string]string{"0.8.0": "0.8.0", "0.9.0": "0.8.0", "0.10.0": "0.9.0"} {
		if got := binaryBaseline(t, version); got != want {
			t.Errorf("%s selects %s, want %s", version, got, want)
		}
	}
}

func checkSDKVersion(t *testing.T, dir, want string) {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(dir, "Package.resolved"))
	if err != nil {
		t.Fatal(err)
	}
	var lock struct {
		Pins []struct {
			Identity string
			State    struct{ Version string }
		}
	}
	if err := json.Unmarshal(data, &lock); err != nil {
		t.Fatal(err)
	}
	for _, pin := range lock.Pins {
		if pin.Identity == "nucleus-sdk" && pin.State.Version == want {
			return
		}
	}
	t.Fatalf("expected published nucleus-sdk %s in Package.resolved", want)
}
