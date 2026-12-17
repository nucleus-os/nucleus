package fixture

import (
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
)

// TestCandidateSDK exercises the release for every platform before a version
// names it. The exported sdk.release archive's package becomes a repository
// the public URL mirrors to, so a fresh copy of the consumer resolves its
// version requirement against exactly that tree, while each binary comes
// from the download the manifest names, which the platform's own package
// already published. The lockfile must hold the candidate, and this host's
// clients must build and run.
func TestCandidateSDK(t *testing.T) {
	release := os.Getenv("NUCLEUS_SDK_CANDIDATE")
	if release == "" {
		t.Skip("requires an exported sdk.release archive")
	}
	source, err := filepath.Abs(filepath.Join("../../..", consumer))
	if err != nil {
		t.Fatal(err)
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
	checkSDKVersion(t, dir, version)
	buildAndRunClients(t, command)
}
