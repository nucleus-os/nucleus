package cache

import (
	"context"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func exists(path string) bool { _, err := os.Stat(path); return err == nil }

func write(content string) func(string) error {
	return func(staging string) error { return os.WriteFile(staging, []byte(content), 0600) }
}

func TestUseInstallsOnceAcrossConcurrentUsers(t *testing.T) {
	store := At(t.TempDir())
	var installs atomic.Int32
	var group sync.WaitGroup
	for range 16 {
		group.Add(1)
		go func() {
			defer group.Done()
			lease, err := store.Use(context.Background(), "entry", exists, func(staging string) error {
				installs.Add(1)
				time.Sleep(20 * time.Millisecond)
				return write("payload")(staging)
			})
			if err != nil {
				t.Error(err)
				return
			}
			defer lease.Release()
			if data, err := os.ReadFile(lease.Path); err != nil || string(data) != "payload" {
				t.Errorf("read %q, %v", data, err)
			}
		}()
	}
	group.Wait()
	if installs.Load() != 1 {
		t.Fatalf("installed %d times", installs.Load())
	}
}

func TestPruneReclaimsIdleEntriesOldestFirstAndSkipsLeased(t *testing.T) {
	store := At(t.TempDir())
	ctx := context.Background()
	old := time.Now().Add(-time.Hour)
	for i, name := range []string{"oldest", "older", "newest"} {
		lease, err := store.Use(ctx, name, exists, write("0123456789"))
		if err != nil {
			t.Fatal(err)
		}
		lease.Release()
		stamp := old.Add(time.Duration(i) * time.Minute)
		if err := os.Chtimes(lease.Path, stamp, stamp); err != nil {
			t.Fatal(err)
		}
	}
	// The oldest is in use, so the next oldest goes in its place.
	held, err := store.Use(ctx, "oldest", exists, write("unused"))
	if err != nil {
		t.Fatal(err)
	}
	stamp := old
	_ = os.Chtimes(held.Path, stamp, stamp)
	total, err := Prune(20, store)
	if err != nil {
		t.Fatal(err)
	}
	if total != 20 || !exists(filepath.Join(store.root, "oldest")) || exists(filepath.Join(store.root, "older")) {
		t.Fatalf("total %d; oldest %t older %t", total, exists(filepath.Join(store.root, "oldest")), exists(filepath.Join(store.root, "older")))
	}
	held.Release()
	if total, err = Prune(10, store); err != nil || total != 10 || exists(filepath.Join(store.root, "oldest")) {
		t.Fatalf("after release: total %d, %v; oldest %t", total, err, exists(filepath.Join(store.root, "oldest")))
	}
}

func TestUseReinstallsAnEntryThatFailsValidation(t *testing.T) {
	store := At(t.TempDir())
	ctx := context.Background()
	lease, err := store.Use(ctx, "entry", exists, write("first"))
	if err != nil {
		t.Fatal(err)
	}
	lease.Release()
	valid := func(path string) bool { data, _ := os.ReadFile(path); return string(data) == "second" }
	if lease, err = store.Use(ctx, "entry", valid, write("second")); err != nil {
		t.Fatal(err)
	}
	defer lease.Release()
	if data, _ := os.ReadFile(lease.Path); string(data) != "second" {
		t.Fatalf("got %q", data)
	}
}
