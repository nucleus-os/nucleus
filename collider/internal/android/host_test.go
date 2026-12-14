package android

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestInstallPackageKeepsOnlyUnchangedFiles(t *testing.T) {
	previous, next, other := t.TempDir(), t.TempDir(), t.TempDir()
	write := func(dir, name, body string) {
		t.Helper()
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	for _, dir := range []string{previous, next} {
		write(dir, "Sources/Keep.swift", "keep")
	}
	write(previous, "Sources/Removed.swift", "old")
	write(previous, "Package.swift", "old")
	write(next, "Package.swift", "new")
	write(other, "file", "untouched")
	if err := os.Symlink(other, filepath.Join(previous, "Generated")); err != nil {
		t.Fatal(err)
	}
	write(next, "Generated/file", "new")
	kept := filepath.Join(previous, "Sources/Keep.swift")
	before, err := os.Stat(kept)
	if err != nil {
		t.Fatal(err)
	}
	if err := installPackage(next, previous); err != nil {
		t.Fatal(err)
	}
	if after, err := os.Stat(kept); err != nil || !os.SameFile(before, after) || !before.ModTime().Equal(after.ModTime()) {
		t.Fatalf("replaced an unchanged input: %v", err)
	}
	if _, err := os.Stat(filepath.Join(previous, "Sources/Removed.swift")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("stale source: %v", err)
	}
	for path, want := range map[string]string{
		filepath.Join(previous, "Generated/file"): "new",
		filepath.Join(previous, "Package.swift"):  "new",
		filepath.Join(other, "file"):              "untouched",
	} {
		if data, err := os.ReadFile(path); err != nil || string(data) != want {
			t.Errorf("%s: got %q, %v", path, data, err)
		}
	}
}
