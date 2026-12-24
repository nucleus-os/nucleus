package fixture

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/sdkfixture"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
)

// TestStagedClient builds the browser fixture against the finished native
// package, with the same local mirror and download cache as qualification.
func TestStagedClient(t *testing.T) {
	archive := os.Getenv("NUCLEUS_NATIVE_PACKAGE")
	if archive == "" {
		t.Skip("provide a finished desktop package")
	}
	state := t.TempDir()
	staged, err := sdkrepo.Stage(t.Context(), archive, filepath.Join(state, "sdk"), swiftPMCache(state))
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS("../../../integration-tests/web-client")); err != nil {
		t.Fatal(err)
	}
	if err := sdkfixture.Select(dir, staged.Version); err != nil {
		t.Fatal(err)
	}
	swift := func(op string, args ...string) {
		t.Helper()
		cmd := isolatedSwift(t, state, dir, op, args...)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatal(err)
		}
	}
	swift("package", "config", "set-mirror", "--original", sdkfixture.URL, "--mirror", staged.Mirror)
	swift("package", "resolve")
	if pin := resolvedSDK(t, dir); pin.Version != staged.Version {
		t.Fatalf("Package.resolved pins nucleus-sdk as %+v, want the staged %s", pin, staged.Version)
	}
	swift("build", "--disable-automatic-resolution")
}
