package fixture

import (
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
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
			swift := func(op string, args ...string) {
				options := []string{op, "--scratch-path", filepath.Join(state, "build"), "--cache-path", filepath.Join(state, "cache"), "--security-path", filepath.Join(state, "security"), "--config-path", filepath.Join(state, "config")}
				run(t, dir, "swift", append(options, args...)...)
			}
			if mirror != "" {
				swift("package", "config", "set-mirror", "--original", sdkURL, "--mirror", mirror)
			}
			swift("package", "resolve")
			swift("package", "resolve", "nucleus-sdk", "--version", version)
			swift("build", "--disable-automatic-resolution")
			if dir == client {
				swift("run", "--skip-build", "GPUConsumer")
				swift("run", "--skip-build", "FoundationConsumer")
				if platform == "linux" {
					swift("run", "--skip-build", "DesktopConsumer")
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
