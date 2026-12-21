package identity

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestSnapshotMatchesGitSelections(t *testing.T) {
	root := t.TempDir()
	ctx := t.Context()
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
	run("init", "-q")
	if err := os.Mkdir(filepath.Join(root, "pkg"), 0755); err != nil {
		t.Fatal(err)
	}
	write("pkg/dirty", "original")
	write("pkg/file[1]", "literal")
	write("pkg/file1", "sibling")
	write("pkg/gone", "gone")
	write("pkg-extra", "other")
	write(".gitignore", "ignored\n")
	run("add", ".")
	write("pkg/dirty", "edited")
	write("pkg/new file", "new")
	write("pkg/ignored", "ignored")
	if err := os.Remove(filepath.Join(root, "pkg/gone")); err != nil {
		t.Fatal(err)
	}
	held := WithSnapshot(ctx)
	for _, paths := range [][]string{
		{"pkg"}, {"pkg/dirty", "pkg", "pkg"}, {"pkg/file[1]"},
		{"pkg/new file", "pkg-extra"}, {"pkg/gone"}, {"missing"}, {"."},
	} {
		want, err := GitSources(ctx, root, paths)
		if err != nil {
			t.Fatal(err)
		}
		if got, err := GitSources(held, root, paths); err != nil || !slices.Equal(got, want) {
			t.Fatalf("%v: snapshot %v (%v), Git %v", paths, got, err, want)
		}
	}
	write("pkg/dirty", "another edit")
	selection := []string{"pkg/dirty"}
	current, err := GitSources(ctx, root, selection)
	if err != nil {
		t.Fatal(err)
	}
	if prior, err := GitSources(held, root, selection); err != nil || len(prior) != 1 || slices.Equal(prior, current) {
		t.Fatalf("overlapping selection lost the first edit: %v, %v", prior, err)
	}
}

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
