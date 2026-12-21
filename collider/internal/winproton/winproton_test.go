package winproton

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

// A runner tree changed in any way the digest covers is refused and,
// without a source to import from, reported as damaged and left in place.
func TestUseRejectsChangedTree(t *testing.T) {
	for _, change := range []string{"payload", "executable", "symlink", "extra"} {
		t.Run(change, func(t *testing.T) {
			root := t.TempDir()
			store := cache.At(root)
			must := func(err error) {
				t.Helper()
				if err != nil {
					t.Fatal(err)
				}
			}
			dir := filepath.Join(root, "fixture")
			must(os.Mkdir(dir, 0700))
			must(os.WriteFile(dir+"/proton", []byte("runner"), 0700))
			must(os.Symlink("proton", dir+"/link"))
			digest, err := TreeDigest(dir)
			must(err)
			must(os.Rename(dir, filepath.Join(root, digest)))
			dir = filepath.Join(root, digest)
			lease, err := Use(t.Context(), store, digest, "")
			must(err)
			lease.Release()
			switch change {
			case "payload":
				must(os.WriteFile(dir+"/proton", []byte("broken"), 0700))
			case "executable":
				must(os.Chmod(dir+"/proton", 0600))
			case "symlink":
				must(os.Remove(dir + "/link"))
				must(os.Symlink("./proton", dir+"/link"))
			case "extra":
				must(os.WriteFile(dir+"/user_settings.py", nil, 0600))
			}
			lease, err = Use(t.Context(), store, digest, "")
			if err == nil {
				lease.Release()
				t.Fatal("accepted a changed runner")
			}
			if !strings.Contains(err.Error(), "damaged, with SHA-256") {
				t.Fatal(err)
			}
			if _, err := os.Lstat(dir + "/proton"); err != nil {
				t.Fatalf("removed the damaged runner: %v", err)
			}
		})
	}
}
