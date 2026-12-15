package fixture

import (
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
)

// TestSamples runs outside the production graph. Samples consume a staged
// or already published SDK and can never become inputs to its build.
func TestSamples(t *testing.T) {
	revision := os.Getenv("NUCLEUS_SAMPLES_REVISION")
	if revision == "" {
		t.Skip("requires a samples commit")
	}
	if !regexp.MustCompile("^[0-9a-f]{40}$").MatchString(revision) {
		t.Fatal("expected a full samples revision")
	}
	platform := "linux"
	if runtime.GOOS == "darwin" {
		platform = "macos"
	}
	root, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	tmp := t.TempDir()
	run := func(t *testing.T, dir, name string, args ...string) {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), name, args...)
		cmd.Dir = dir
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatalf("%s %v: %v", name, args, err)
		}
	}
	repo := filepath.Join(tmp, "samples")
	run(t, tmp, "git", "init", "-q", repo)
	run(t, repo, "git", "fetch", "--depth=1", "https://github.com/nucleus-os/samples.git", revision)
	run(t, repo, "git", "checkout", "-q", "--detach", "FETCH_HEAD")
	version := os.Getenv("NUCLEUS_SDK_VERSION")
	var mirror string
	if version == "" {
		snapshot := filepath.Join(tmp, "package.tar")
		slice := "sdk.slice." + platform
		run(t, root, "collider", "build", slice, "--output", slice+":package="+snapshot)
		local := filepath.Join(tmp, "sdk")
		version, err = sdkrepo.Materialize(t.Context(), snapshot, local)
		if err != nil {
			t.Fatal(err)
		}
		mirror = (&url.URL{Scheme: "file", Path: filepath.Join(local, "nucleus-sdk.git")}).String()
	} else if !regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`).MatchString(version) {
		t.Fatal("invalid SDK version")
	}
	manifests, err := filepath.Glob(filepath.Join(repo, "*", "Package.swift"))
	if err != nil || len(manifests) == 0 {
		t.Fatal("missing sample packages", err)
	}
	client := filepath.Join(tmp, "consumer")
	if err := os.CopyFS(client, os.DirFS(filepath.Join(root, consumer))); err != nil {
		t.Fatal(err)
	}
	manifests = append(manifests, filepath.Join(client, "Package.swift"))
	// Keep only the linked executables after the baseline subtest removes
	// its SwiftPM build, including all the original frameworks.
	var baseline, previous string
	probes := []string{"GPUConsumer", "FoundationConsumer"}
	if platform == "macos" && mirror == "" {
		previous = binaryBaseline(t, version)
		baseline = filepath.Join(tmp, "baseline")
		if err := os.CopyFS(baseline, os.DirFS(filepath.Join(root, consumer))); err != nil {
			t.Fatal(err)
		}
		manifests = slices.Insert(manifests, len(manifests)-1, filepath.Join(baseline, "Package.swift"))
	}
	for _, manifest := range manifests {
		dir := filepath.Dir(manifest)
		policy, err := os.ReadFile(filepath.Join(dir, "platforms"))
		if err == nil && !slices.Contains(strings.Fields(string(policy)), platform) {
			continue
		}
		if err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
		t.Run(filepath.Base(dir), func(t *testing.T) {
			state := t.TempDir()
			command := func(op string, args ...string) []string {
				options := []string{op, "--scratch-path", filepath.Join(state, "build"), "--cache-path", filepath.Join(state, "cache"), "--security-path", filepath.Join(state, "security"), "--config-path", filepath.Join(state, "config")}
				return append(options, args...)
			}
			swift := func(op string, args ...string) {
				run(t, dir, "swift", command(op, args...)...)
			}
			if mirror != "" {
				swift("package", "config", "set-mirror", "--original", sdkURL, "--mirror", mirror)
			}
			swift("package", "resolve")
			want := version
			if dir == baseline {
				want = previous
			}
			swift("package", "resolve", "nucleus-sdk", "--version", want)
			if mirror == "" {
				checkSDKVersion(t, dir, want)
			}
			swift("build", "--disable-automatic-resolution")
			if dir == client {
				swift("run", "--skip-build", "GPUConsumer")
				swift("run", "--skip-build", "FoundationConsumer")
				if platform == "linux" {
					swift("run", "--skip-build", "DesktopConsumer")
				}
			}
			if baseline != "" && (dir == baseline || dir == client) {
				cmd := exec.CommandContext(t.Context(), "swift", command("build", "--show-bin-path", "--disable-automatic-resolution")...)
				cmd.Dir, cmd.Stderr = dir, os.Stderr
				out, err := cmd.Output()
				if err != nil {
					t.Fatal(err)
				}
				bin := strings.TrimSpace(string(out))
				for _, probe := range probes {
					saved := filepath.Join(tmp, "linked-"+probe)
					if dir == baseline {
						if err := os.Rename(filepath.Join(bin, probe), saved); err != nil {
							t.Fatal(err)
						}
						continue
					}
					target := filepath.Join(bin, "linked-"+probe)
					if err := os.Rename(saved, target); err != nil {
						t.Fatal(err)
					}
					t.Logf("running unchanged %s linked with %s beside %s frameworks", probe, previous, version)
					run(t, bin, target)
				}
			}
			if _, err := os.Stat(filepath.Join(dir, "Tests")); err == nil {
				swift("test", "--disable-automatic-resolution")
			} else if !os.IsNotExist(err) {
				t.Fatal(err)
			}
		})
	}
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
