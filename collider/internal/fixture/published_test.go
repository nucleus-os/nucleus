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

func buildPublishedClient(t *testing.T, source, version string, products ...string) string {
	t.Helper()
	state := t.TempDir()
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(source)); err != nil {
		t.Fatal(err)
	}
	command := func(op string, args ...string) *exec.Cmd {
		opts := []string{op, "--scratch-path", filepath.Join(state, "build"), "--cache-path", filepath.Join(state, "cache"), "--security-path", filepath.Join(state, "security"), "--config-path", filepath.Join(state, "config")}
		cmd := exec.CommandContext(t.Context(), "swift", append(opts, args...)...)
		cmd.Dir, cmd.Stderr = dir, os.Stderr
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
