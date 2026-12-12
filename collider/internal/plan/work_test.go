package plan

import (
	"os"
	"path/filepath"
	"testing"
)

func TestAResolutionAloneReturnsToTheSameDirectory(t *testing.T) {
	workspace := t.TempDir()
	first, leave, err := claimWork(workspace)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(first, "left"), nil, 0600); err != nil {
		t.Fatal(err)
	}

	// A resolution that overlaps takes a directory of its own.
	beside, leaveBeside, err := claimWork(workspace)
	if err != nil {
		t.Fatal(err)
	}
	if beside == first {
		t.Fatalf("two resolutions share %s", first)
	}
	leaveBeside()

	// The next resolution alone has the first one's directory, without what
	// the first left in it.
	leave()
	again, leaveAgain, err := claimWork(workspace)
	if err != nil {
		t.Fatal(err)
	}
	defer leaveAgain()
	if again != first {
		t.Fatalf("a resolution alone works in %s, the one before it in %s", again, first)
	}
	if entries, err := os.ReadDir(again); err != nil || len(entries) != 0 {
		t.Fatalf("the directory holds %v: %v", entries, err)
	}
}
