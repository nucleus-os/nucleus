package filelock

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func opened(t *testing.T, path string) *os.File {
	t.Helper()
	file, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { file.Close() })
	return file
}

func TestAnExclusiveLockExcludesEveryOther(t *testing.T) {
	path := filepath.Join(t.TempDir(), "lock")
	first, second := opened(t, path), opened(t, path)
	if err := Try(first, Exclusive); err != nil {
		t.Fatal(err)
	}
	for _, mode := range []Mode{Shared, Exclusive} {
		if err := Try(second, mode); !errors.Is(err, ErrHeld) {
			t.Fatalf("mode %d beside an exclusive lock: %v", mode, err)
		}
	}
	first.Close()
	if err := Try(second, Exclusive); err != nil {
		t.Fatalf("after its holder closed the file: %v", err)
	}
}

func TestSharedLocksKeepAnExclusiveOneOut(t *testing.T) {
	path := filepath.Join(t.TempDir(), "lock")
	first, second, third := opened(t, path), opened(t, path), opened(t, path)
	for _, file := range []*os.File{first, second} {
		if err := Try(file, Shared); err != nil {
			t.Fatal(err)
		}
	}
	if err := Unlock(first); err != nil {
		t.Fatal(err)
	}
	if err := Try(third, Exclusive); !errors.Is(err, ErrHeld) {
		t.Fatalf("beside a shared lock: %v", err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if err := Lock(ctx, third, Exclusive); !errors.Is(err, context.Canceled) {
		t.Fatalf("a cancelled wait: %v", err)
	}
	second.Close()
	if err := Lock(t.Context(), third, Exclusive); err != nil {
		t.Fatal(err)
	}
}

// A lock leaves the contents readable, and its file can take another name or
// none while it is held.
func TestALockedFileIsReadRenamedAndRemoved(t *testing.T) {
	path := filepath.Join(t.TempDir(), "lock")
	file := opened(t, path)
	if err := Try(file, Exclusive); err != nil {
		t.Fatal(err)
	}
	if _, err := file.WriteString("held"); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != "held" {
		t.Fatalf("read %q: %v", data, err)
	}
	if err := os.Rename(path, path+".named"); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(path+".named", path); err != nil {
		t.Fatal(err)
	}
	if err := Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := Try(opened(t, path), Exclusive); err != nil {
		t.Fatalf("a new file of the old name: %v", err)
	}
}

func TestAHolderChangesItsModeWithoutWaitingForItself(t *testing.T) {
	path := filepath.Join(t.TempDir(), "lock")
	file, other := opened(t, path), opened(t, path)
	for _, mode := range []Mode{Shared, Exclusive, Shared, Shared} {
		if err := Try(file, mode); err != nil {
			t.Fatalf("mode %d: %v", mode, err)
		}
	}
	if err := Unlock(file); err != nil {
		t.Fatal(err)
	}
	if err := Try(other, Exclusive); err != nil {
		t.Fatalf("after one unlock: %v", err)
	}
}
