package fixture

import (
	"encoding/json"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
)

// binaryProbes are the executables a macOS version must keep running
// unchanged: linked with the public version before it, they run beside its
// frameworks. They use only what that preceding version has. The rest of
// the consumer exercises what a release adds.
var binaryProbes = []string{"GPUConsumer", "FoundationConsumer"}

// lastUnrelated is the newest public version whose executables the version
// after it need not run, and zero while every version's must. A change
// that deliberately breaks the interface the probes link names the newest
// public version here, and the version it becomes starts over with no
// predecessor.
var lastUnrelated = cijobs.Version{}

// precedes says whether executables linked with a public version must keep
// running beside the frameworks of the version that follows it.
func precedes(tag string) (bool, error) {
	version, err := cijobs.ParseVersion(tag)
	return version.Compare(lastUnrelated) > 0, err
}

func TestAVersionAfterTheLastUnrelatedPrecedesTheNext(t *testing.T) {
	last := lastUnrelated
	later := []cijobs.Version{{Minor: last.Minor, Patch: last.Patch + 1}, {Minor: last.Minor + 1}}
	if got, err := precedes(last.String()); err != nil || got {
		t.Errorf("%s precedes the next version: %t, %v", last, got, err)
	}
	for _, version := range later {
		if got, err := precedes(version.String()); err != nil || !got {
			t.Errorf("%s does not precede the next version: %v", version, err)
		}
	}
	for _, version := range []string{"1.0.0", "0.9", "0.09.0", "0.9.01", "main"} {
		if _, err := precedes(version); err == nil {
			t.Errorf("%s was read as a version", version)
		}
	}
}

// cacheDownloads places a release's binaries where SwiftPM keeps what it
// has downloaded, under the addresses the manifest names. Nothing is public
// before the candidate passes, so SwiftPM finds each one as though it had
// fetched it, and still checks it against the manifest's checksum. SwiftPM
// names a cached download by its address with every character outside an
// identifier replaced. An address it does not find there has no server to
// answer it yet, so a binary that is missed fails the resolution.
func cacheDownloads(t *testing.T, release, cache string) {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(release, "release.json"))
	if err != nil {
		t.Fatal(err)
	}
	var record struct {
		Assets []struct{ Name string }
	}
	if err := json.Unmarshal(data, &record); err != nil {
		t.Fatal(err)
	}
	if len(record.Assets) == 0 {
		t.Fatal("the release records no binary")
	}
	artifacts := filepath.Join(cache, "artifacts")
	if err := os.MkdirAll(artifacts, 0755); err != nil {
		t.Fatal(err)
	}
	for _, asset := range record.Assets {
		key := regexp.MustCompile(`[^A-Za-z0-9_]`).ReplaceAllString(sdk.DownloadURL(asset.Name), "_")
		if err := os.Rename(filepath.Join(release, asset.Name), filepath.Join(artifacts, key)); err != nil {
			t.Fatal(err)
		}
	}
}

// TestCandidateSDK exercises the release for every platform before a version
// names it and before any of it is public. The exported sdk.release
// archive's package becomes a repository the public URL mirrors to, so a
// fresh copy of the consumer resolves its version requirement against
// exactly that tree, and each binary is the archive's own. The lockfile must
// hold the candidate, and this host's clients must build and run. On macOS
// the probes linked with the newest public version, the one this candidate
// follows, must then run unchanged beside the candidate's frameworks.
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
	cacheDownloads(t, unpacked, swiftPMCache(state))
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
	tags, err := exec.CommandContext(t.Context(), "git", "ls-remote", "--tags", "--refs", sdkURL, "0.*").Output()
	if err != nil {
		t.Fatalf("list the public versions: %v", err)
	}
	if len(tags) == 0 {
		t.Log("no public version precedes the candidate")
		return ""
	}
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
