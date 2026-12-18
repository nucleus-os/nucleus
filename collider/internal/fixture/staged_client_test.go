package fixture

import (
	"net/url"
	"os"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
)

func TestStagedClient(t *testing.T) {
	slice, client := os.Getenv("NUCLEUS_NATIVE_SLICE"), os.Getenv("NUCLEUS_NATIVE_CLIENT")
	if slice == "" || client == "" {
		t.Skip("provide a staged slice and clean consumer")
	}
	state := t.TempDir()
	repo := filepath.Join(state, "sdk")
	version, err := sdkrepo.Materialize(t.Context(), slice, repo)
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(client)); err != nil {
		t.Fatal(err)
	}
	// The local mirror contains only the staged tag. Resolve the original
	// manifest against it without changing the consumer's published lock.
	if err := os.Remove(filepath.Join(dir, "Package.resolved")); err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	swift := func(op string, args ...string) {
		t.Helper()
		opts := []string{op, "--security-path", filepath.Join(state, "security"), "--cache-path", filepath.Join(state, "cache")}
		cmd := stockSwift(t, append(opts, args...)...)
		cmd.Dir, cmd.Stdout, cmd.Stderr = dir, os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatal(err)
		}
	}
	mirror := (&url.URL{Scheme: "file", Path: filepath.Join(repo, "nucleus-sdk.git")}).String()
	swift("package", "config", "set-mirror", "--original", sdkURL, "--mirror", mirror)
	swift("package", "resolve")
	if pin := resolvedSDK(t, dir); pin.Version != version {
		t.Fatalf("Package.resolved pins nucleus-sdk as %+v, want the staged %s", pin, version)
	}
	swift("build", "--disable-automatic-resolution")
}
