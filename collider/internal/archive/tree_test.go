package archive

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestWriteIsDeterministicAndRoundTrips(t *testing.T) {
	root := t.TempDir()
	tree := filepath.Join(root, "tree")
	for name, mode := range map[string]os.FileMode{"a/tool": 0700, "a/b/data.txt": 0600} {
		path := filepath.Join(tree, name)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(name), mode); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("b/data.txt", filepath.Join(tree, "a", "link")); err != nil {
		t.Fatal(err)
	}
	first, second := filepath.Join(root, "first.tar"), filepath.Join(root, "second.tar")
	if err := Write(tree, first); err != nil {
		t.Fatal(err)
	}
	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(filepath.Join(tree, "a", "tool"), later, later); err != nil {
		t.Fatal(err)
	}
	if err := Write(tree, second); err != nil {
		t.Fatal(err)
	}
	left, _ := os.ReadFile(first)
	right, _ := os.ReadFile(second)
	if !bytes.Equal(left, right) {
		t.Fatal("archive bytes depend on modification times")
	}

	restored := filepath.Join(root, "restored")
	if err := Extract(first, restored); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(filepath.Join(restored, "a", "tool"))
	if err != nil || info.Mode().Perm() != 0755 {
		t.Fatalf("executable bit not restored: %v %v", info, err)
	}
	if target, err := os.Readlink(filepath.Join(restored, "a", "link")); err != nil || target != "b/data.txt" {
		t.Fatalf("symlink not restored: %q %v", target, err)
	}
}

func TestExtractRejectsEscapingSymlink(t *testing.T) {
	root := t.TempDir()
	tree := filepath.Join(root, "tree")
	if err := os.Mkdir(tree, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("../../outside", filepath.Join(tree, "escape")); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(root, "tree.tar")
	if err := Write(tree, archive); err != nil {
		t.Fatal(err)
	}
	if err := Extract(archive, filepath.Join(root, "restored")); err == nil {
		t.Fatal("extracted a symlink that leaves the tree")
	}
}
