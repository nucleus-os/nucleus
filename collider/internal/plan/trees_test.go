package plan

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

func TestTreeOwnerExit(t *testing.T) {
	const child = "COLLIDER_TEST_TREE_OWNER"
	staging := strings.Repeat("e", 64) + ".partial-123"
	if root := os.Getenv(child); root != "" {
		var killed treeLease
		if err := killed.acquire(root); err != nil {
			t.Fatal(err)
		}
		if err := os.Mkdir(filepath.Join(root, staging), 0700); err != nil {
			t.Fatal(err)
		}
		os.Exit(0)
	}
	root := filepath.Join(t.TempDir(), "trees")
	var reader, other treeLease
	for _, owner := range []*treeLease{&reader, &other} {
		if err := owner.acquire(root); err != nil {
			t.Fatal(err)
		}
	}
	old, recent := strings.Repeat("a", 64), strings.Repeat("b", 64)
	for _, name := range []string{old, recent, "unrelated"} {
		dir := filepath.Join(root, name)
		if err := os.Mkdir(dir, 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "data"), []byte("payload"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	past := time.Now().Add(-time.Hour)
	if err := os.Chtimes(filepath.Join(root, old), past, past); err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(t.Context(), os.Args[0], "-test.run=^TestTreeOwnerExit$")
	cmd.Env = append(os.Environ(), child+"="+root)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("owner: %v %s", err, out)
	}
	if err := other.close(0); err != nil {
		t.Fatal(err)
	}
	check := func(name string, present bool) {
		t.Helper()
		_, err := os.Stat(filepath.Join(root, name))
		if (present && err != nil) || (!present && !os.IsNotExist(err)) {
			t.Fatalf("%s: want present=%v, stat: %v", name, present, err)
		}
	}
	check(old, true)
	check(staging, true)
	entries, _, err := cache.Entries(cache.At(root))
	if err != nil {
		t.Fatal(err)
	}
	var budget int64
	for _, entry := range entries {
		if filepath.Base(entry.Path) == recent {
			budget = entry.Size
		}
	}
	if err := reader.close(budget); err != nil {
		t.Fatal(err)
	}
	check(old, false)
	check(staging, false)
	check(recent, true)
	check("unrelated", true)
}
