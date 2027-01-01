package execution

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/filelock"
)

func TestHistoryDetectsInterruptedOwner(t *testing.T) {
	workspace := t.TempDir()
	dir := filepath.Join(workspace, ".bitmeadow", "runs", "test-run")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	lease, err := filelock.Open(filepath.Join(dir, "lease"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { lease.Close() })
	if err := filelock.Try(lease, filelock.Exclusive); err != nil {
		t.Fatal(err)
	}
	check := func(expected string) {
		t.Helper()
		runs, err := History(workspace)
		if err != nil || len(runs) != 1 || runs[0].State != expected {
			t.Fatalf("want %s, got %v (%v)", expected, runs, err)
		}
	}
	check("running")
	if err := lease.Close(); err != nil {
		t.Fatal(err)
	}
	check("interrupted")
}
