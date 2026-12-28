package swiftpmstage

import (
	"os"
	"path/filepath"
)

// OpenScratch prepares the directory at path for SwiftPM to build in, and
// keeps what an earlier build left there. The compiler's module caches name
// the absolute path they were built at and refuse to work at another, so a
// directory that has moved, as it does with its checkout, starts empty.
func OpenScratch(path string) error {
	mark := filepath.Join(path, ".built-at")
	if held, err := os.ReadFile(mark); err == nil && string(held) == path {
		return nil
	}
	if err := os.RemoveAll(path); err != nil {
		return err
	}
	if err := os.MkdirAll(path, 0755); err != nil {
		return err
	}
	return os.WriteFile(mark, []byte(path), 0644)
}
