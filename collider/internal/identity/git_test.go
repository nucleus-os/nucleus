package identity

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestEffectiveSourceKeySurvivesCommit(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	run := func(args ...string) {
		t.Helper()
		if _, err := git(ctx, root, nil, args...); err != nil {
			t.Fatal(err)
		}
	}
	write := func(name, value string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(root, name), []byte(value), 0644); err != nil {
			t.Fatal(err)
		}
	}
	key := func() string {
		t.Helper()
		sources, err := GitSources(ctx, root, []string{"."})
		if err != nil {
			t.Fatal(err)
		}
		key, _, err := (Inputs{Task: "example", Role: "linux", Sources: sources}).Key()
		if err != nil {
			t.Fatal(err)
		}
		return key
	}

	run("init", "-q")
	run("config", "user.name", "Collider Test")
	run("config", "user.email", "collider@example.invalid")
	write("source", "before")
	run("add", ".")
	run("commit", "-qm", "base")
	before := key()
	// A snapshot reads a selection once; without one, every read is current.
	held := WithSnapshot(ctx)
	first, err := GitSources(held, root, []string{"."})
	if err != nil {
		t.Fatal(err)
	}
	write("source", "after")
	if again, err := GitSources(held, root, []string{"."}); err != nil || len(again) != 1 || again[0] != first[0] {
		t.Fatalf("a snapshot read the checkout twice: %v, %v", again, err)
	}
	if err := os.Chmod(filepath.Join(root, "source"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("source", filepath.Join(root, "link")); err != nil {
		t.Fatal(err)
	}
	dirty := key()
	if dirty == before {
		t.Fatal("dirty edit did not change the key")
	}
	run("add", ".")
	run("commit", "-qm", "edit")
	if committed := key(); committed != dirty {
		t.Fatalf("committing changed the key: %s != %s", committed, dirty)
	}
	if err := os.Remove(filepath.Join(root, "source")); err != nil {
		t.Fatal(err)
	}
	deleted := key()
	run("add", "-A")
	run("commit", "-qm", "delete")
	if committed := key(); committed != deleted || deleted == dirty {
		t.Fatalf("deletion key mismatch: dirty %s, committed %s", deleted, committed)
	}
}
