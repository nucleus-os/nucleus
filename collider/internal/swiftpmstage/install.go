// Package swiftpmstage keeps unchanged package inputs stable for Swift Build.
package swiftpmstage

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
)

// Keep an unchanged file and its modification time. Replacing every file
// makes Swift Build recompile the entire destination on a one-file edit.
// Walk only matching directories. Never follow links in a previous stage.
func Install(next, path string) error {
	old, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return os.Rename(next, path)
	}
	if err != nil {
		return err
	}
	fresh, err := os.Lstat(next)
	if err != nil {
		return err
	}
	if old.IsDir() && fresh.IsDir() {
		previous, err := os.ReadDir(path)
		if err != nil {
			return err
		}
		entries, err := os.ReadDir(next)
		if err != nil {
			return err
		}
		keep := make(map[string]bool, len(entries))
		for _, entry := range entries {
			name := entry.Name()
			keep[name] = true
			if err := Install(filepath.Join(next, name), filepath.Join(path, name)); err != nil {
				return err
			}
		}
		for _, entry := range previous {
			if !keep[entry.Name()] {
				if err := os.RemoveAll(filepath.Join(path, entry.Name())); err != nil {
					return err
				}
			}
		}
		return nil
	}
	if old.Mode().IsRegular() && old.Mode() == fresh.Mode() && old.Size() == fresh.Size() {
		a, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		b, err := os.ReadFile(next)
		if err != nil {
			return err
		}
		if bytes.Equal(a, b) {
			return nil
		}
	}
	if old.IsDir() || fresh.IsDir() {
		if err := os.RemoveAll(path); err != nil {
			return err
		}
	}
	return os.Rename(next, path)
}
