package sdkresolve

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
)

// A mirror answers for the public repository, so the pin counts whatever
// address the lockfile names, and a lockfile without the SDK pins nothing.
func TestPinnedReadsTheSDKWhereverItCameFrom(t *testing.T) {
	project := t.TempDir()
	lock := func(text string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(project, "Package.resolved"), []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
	lock(`{"pins": [
		{"identity": "other", "location": "https://example.com/other", "state": {"revision": "a", "version": "1.0.0"}},
		{"identity": "bitmeadow-sdk", "location": "file:///mirror/bitmeadow-sdk.git", "state": {"revision": "b", "version": "0.9999.7"}}
	]}`)
	pin, err := Pinned(project)
	if err != nil {
		t.Fatal(err)
	}
	if want := (bitmeadowbuild.Pin{Version: "0.9999.7", Revision: "b"}); pin != want {
		t.Errorf("got %+v, want %+v", pin, want)
	}
	lock(`{"pins": [{"identity": "other", "state": {"revision": "a", "version": "1.0.0"}}]}`)
	if pin, err := Pinned(project); err == nil {
		t.Errorf("accepted a lockfile without the SDK as %+v", pin)
	}
}

// A platform whose download nothing here can judge fails the release.
func TestADownloadNothingVerifiesIsRefused(t *testing.T) {
	directory := t.TempDir()
	if Installs(t.Context(), directory, "BitmeadowPlan9.json", filepath.Join(directory, "asset"), directory, bitmeadowbuild.Pin{}) == nil {
		t.Error("accepted a download of a platform nothing verifies")
	}
}
