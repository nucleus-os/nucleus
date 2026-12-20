package winroot

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestADigestFollowsEveryFileItsPartsHold(t *testing.T) {
	write := func(root, name, body string) {
		path := filepath.Join(root, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	tree := func(edit func(root string)) string {
		root := t.TempDir()
		write(root, "include/vector", "vector")
		write(root, "lib/x64/library.lib", "library")
		write(root, "bin/unread.exe", "unread")
		if edit != nil {
			edit(root)
		}
		digest, err := Digest(root, []string{"include", filepath.Join("lib", "x64")})
		if err != nil {
			t.Fatal(err)
		}
		return digest
	}
	declared := tree(nil)
	if again := tree(func(root string) { write(root, "bin/unread.exe", "another") }); again != declared {
		t.Error("a file outside the parts changed the digest")
	}
	for name, edit := range map[string]func(root string){
		"an edited file": func(root string) { write(root, "include/vector", "serviced") },
		"an added file":  func(root string) { write(root, "include/string", "string") },
		"a renamed file": func(root string) {
			if err := os.Rename(filepath.Join(root, "include", "vector"), filepath.Join(root, "include", "list")); err != nil {
				t.Fatal(err)
			}
		},
	} {
		if tree(edit) == declared {
			t.Errorf("%s left the digest as it was", name)
		}
	}
	if _, err := Digest(t.TempDir(), []string{"include"}); err == nil {
		t.Error("a tree without its part has a digest")
	}
}

func TestARecordedDigestLastsWhileNoFileChanges(t *testing.T) {
	root, records := t.TempDir(), t.TempDir()
	path := filepath.Join(root, "include", "vector")
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	read := func(body string, at time.Time) string {
		t.Helper()
		if err := errors.Join(os.WriteFile(path, []byte(body), 0644), os.Chtimes(path, at, at)); err != nil {
			t.Fatal(err)
		}
		digest, err := recorded(root, []string{"include"}, records)
		if err != nil {
			t.Fatal(err)
		}
		return digest
	}
	installed := time.Unix(1_000_000, 0)
	first := read("one", installed)
	if again := read("one", installed); again != first {
		t.Errorf("an unchanged tree reads %s, then %s", first, again)
	}
	serviced := read("two", installed.Add(time.Second))
	if want, err := Digest(root, []string{"include"}); err != nil || serviced == first || serviced != want {
		t.Errorf("a serviced tree reads %s, want %s (%v)", serviced, want, err)
	}
}
