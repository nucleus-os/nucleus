package plan

import (
	"os"
	"os/exec"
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

// Simulate an interrupted owner by exiting without releasing the lock.
// Another resolution must reclaim only the now-abandoned directory.
func TestWorkOwnerExit(t *testing.T) {
	const child = "COLLIDER_TEST_WORK_OWNER"
	if root := os.Getenv(child); root != "" {
		dir, release, err := claimWork(root)
		if err != nil {
			t.Fatal(err)
		}
		defer release()
		if err := os.WriteFile(filepath.Join(dir, "orphan"), []byte("discard"), 0600); err != nil {
			t.Fatal(err)
		}
		os.Exit(0)
	}
	root := t.TempDir()
	active, leave, err := claimWork(root)
	if err != nil {
		t.Fatal(err)
	}
	defer leave()
	live := filepath.Join(active, "live")
	if err := os.WriteFile(live, []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(t.Context(), os.Args[0], "-test.run=^TestWorkOwnerExit$")
	cmd.Env = append(os.Environ(), child+"="+root)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("owner: %v %s", err, out)
	}
	abandoned := filepath.Join(filepath.Dir(active), "1")
	if _, err := os.Stat(filepath.Join(abandoned, "orphan")); err != nil {
		t.Fatal(err)
	}
	reclaimed, finish, err := claimWork(root)
	if err != nil {
		t.Fatal(err)
	}
	defer finish()
	if reclaimed != abandoned {
		t.Fatal("did not reuse abandoned directory")
	}
	if entries, err := os.ReadDir(reclaimed); err != nil || len(entries) != 0 {
		t.Fatalf("residue %v: %v", entries, err)
	}
	if data, err := os.ReadFile(live); err != nil || string(data) != "keep" {
		t.Fatalf("live owner lost its work: %v", err)
	}
}
