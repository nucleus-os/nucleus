package fixture

import (
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
)

// binaryProbes are the executables a macOS version must keep running
// unchanged: linked with the public version before it, they run beside its
// frameworks. They use only what that preceding version has. The rest of
// the consumer exercises what a release adds.
var binaryProbes = []string{"GPUConsumer", "FoundationConsumer"}

// lastUnrelated is the minor of the newest public version whose executables
// the version after it need not run: 0.7.0 delivered sources and no
// binaries. A change that deliberately breaks the interface the probes link
// names the newest public version here, and the version it becomes starts
// over with no predecessor.
const lastUnrelated = 7

var minorVersion = regexp.MustCompile(`^0\.(0|[1-9][0-9]{0,8})\.0$`)

// precedes says whether executables linked with a public version must keep
// running beside the frameworks of the version that follows it.
func precedes(version string) (bool, error) {
	named := minorVersion.FindStringSubmatch(version)
	if named == nil {
		return false, fmt.Errorf("the public version %q is no 0.N.0", version)
	}
	minor, err := strconv.Atoi(named[1])
	return minor > lastUnrelated, err
}

func TestOnlyABinaryVersionPrecedesTheNext(t *testing.T) {
	for version, want := range map[string]bool{"0.7.0": false, "0.8.0": true, "0.33.0": true} {
		if got, err := precedes(version); err != nil || got != want {
			t.Errorf("%s precedes the next version: %t, %v, want %t", version, got, err, want)
		}
	}
	for _, version := range []string{"1.0.0", "0.9.1", "0.09.0", "main"} {
		if _, err := precedes(version); err == nil {
			t.Errorf("%s was read as a version 0.N.0", version)
		}
	}
}

// TestCandidateSDK exercises the release for every platform before a version
// names it. The exported sdk.release archive's package becomes a repository
// the public URL mirrors to, so a fresh copy of the consumer resolves its
// version requirement against exactly that tree, while each binary comes
// from the download the manifest names, which the platform's own package
// already published. The lockfile must hold the candidate, and this host's
// clients must build and run. On macOS the probes linked with the newest
// public version, the one this candidate follows, must then run unchanged
// beside the candidate's frameworks.
func TestCandidateSDK(t *testing.T) {
	release := os.Getenv("NUCLEUS_SDK_CANDIDATE")
	if release == "" {
		t.Skip("requires an exported sdk.release archive")
	}
	source, err := filepath.Abs(filepath.Join("../../..", consumer))
	if err != nil {
		t.Fatal(err)
	}
	saved := t.TempDir()
	var preceding string
	if runtime.GOOS == "darwin" {
		// The subtest removes its whole build, the preceding version's
		// frameworks with it. Only the linked executables survive.
		if !t.Run("preceding", func(t *testing.T) { preceding = linkWithPrecedingVersion(t, source, saved) }) {
			return
		}
	}
	state := t.TempDir()
	unpacked := filepath.Join(state, "release")
	if err := archive.Extract(release, unpacked); err != nil {
		t.Fatal(err)
	}
	tree := filepath.Join(state, "package.tar")
	if err := archive.Write(filepath.Join(unpacked, "package"), tree); err != nil {
		t.Fatal(err)
	}
	repository := filepath.Join(state, "sdk")
	version, err := sdkrepo.Materialize(t.Context(), tree, repository)
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(source)); err != nil {
		t.Fatal(err)
	}
	command := func(op string, args ...string) *exec.Cmd {
		return isolatedSwift(t, state, dir, op, args...)
	}
	swift := func(op string, args ...string) {
		t.Helper()
		cmd := command(op, args...)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatalf("swift %s %v: %v", op, args, err)
		}
	}
	mirror := (&url.URL{Scheme: "file", Path: filepath.Join(repository, "nucleus-sdk.git")}).String()
	swift("package", "config", "set-mirror", "--original", sdkURL, "--mirror", mirror)
	swift("package", "resolve")
	if pin := resolvedSDK(t, dir); pin.Version != version {
		t.Fatalf("Package.resolved pins nucleus-sdk as %+v, want the candidate %s", pin, version)
	}
	bin := buildAndRunClients(t, command)
	if preceding == "" {
		return
	}
	for _, probe := range binaryProbes {
		linked := "linked-" + probe
		if err := os.Rename(filepath.Join(saved, probe), filepath.Join(bin, linked)); err != nil {
			t.Fatal(err)
		}
		t.Logf("running unchanged %s linked with %s beside the candidate's frameworks", probe, preceding)
		runClient(t, bin, linked)
	}
}

// linkWithPrecedingVersion builds the probes in a fresh copy of the consumer
// that resolves the public URL as any application does today, which selects
// the newest public version: the one a candidate follows. It moves the
// linked executables alone into saved and returns that version, or nothing
// when no public version precedes the candidate.
func linkWithPrecedingVersion(t *testing.T, source, saved string) string {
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
	resolve := command("package", "resolve")
	resolve.Stdout = os.Stdout
	if err := resolve.Run(); err != nil {
		t.Fatalf("swift package resolve: %v", err)
	}
	newest := resolvedSDK(t, dir).Version
	related, err := precedes(newest)
	if err != nil {
		t.Fatal(err)
	}
	if !related {
		t.Logf("no executable linked with %s must run beside the candidate", newest)
		return ""
	}
	for _, probe := range binaryProbes {
		build := command("build", "--disable-automatic-resolution", "--product", probe)
		build.Stdout = os.Stdout
		if err := build.Run(); err != nil {
			t.Fatalf("%s does not build with %s, the newest public version: %v. The probes use only what the "+
				"preceding version has: exercise an addition in the rest of the consumer, and record a "+
				"deliberate break of their interface in lastUnrelated", probe, newest, err)
		}
	}
	out, err := command("build", "--show-bin-path", "--disable-automatic-resolution").Output()
	if err != nil {
		t.Fatal(err)
	}
	bin := strings.TrimSpace(string(out))
	for _, probe := range binaryProbes {
		if err := os.Rename(filepath.Join(bin, probe), filepath.Join(saved, probe)); err != nil {
			t.Fatal(err)
		}
	}
	return newest
}
