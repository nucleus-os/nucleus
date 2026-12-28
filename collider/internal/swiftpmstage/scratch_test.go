package swiftpmstage

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

// A build's products survive the next build in the same place, and none of
// them follow a checkout that moves.
func TestScratchStartsEmptyOnceItsCheckoutMoves(t *testing.T) {
	root := t.TempDir()
	checkout := filepath.Join(root, "checkout")
	scratch := filepath.Join(checkout, "scratch")
	open := func(path string) {
		t.Helper()
		if err := OpenScratch(path); err != nil {
			t.Fatal(err)
		}
	}
	module := func(path string) string { return filepath.Join(path, "cache", "module.pcm") }

	// A directory from before places were recorded can be from anywhere.
	if err := os.MkdirAll(filepath.Dir(module(scratch)), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(module(scratch), nil, 0644); err != nil {
		t.Fatal(err)
	}
	open(scratch)
	if _, err := os.Stat(module(scratch)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("a module of unknown origin was kept: %v", err)
	}

	if err := os.MkdirAll(filepath.Dir(module(scratch)), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(module(scratch), nil, 0644); err != nil {
		t.Fatal(err)
	}
	open(scratch)
	if _, err := os.Stat(module(scratch)); err != nil {
		t.Fatalf("a second build in place lost its module: %v", err)
	}

	moved := filepath.Join(root, "moved")
	if err := os.Rename(checkout, moved); err != nil {
		t.Fatal(err)
	}
	scratch = filepath.Join(moved, "scratch")
	open(scratch)
	if _, err := os.Stat(module(scratch)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("the module followed its checkout: %v", err)
	}
}
