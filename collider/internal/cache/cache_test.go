package cache

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/filelock"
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
		group.Go(func() {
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
		})
	}
	group.Wait()
	if installs.Load() != 1 {
		t.Fatalf("installed %d times", installs.Load())
	}
}

// Users that all found an entry missing each get it while the others still
// hold it: none waits for a moment when nobody uses the entry.
func TestUsersOfANewEntryHoldItTogether(t *testing.T) {
	store := At(t.TempDir())
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	const users = 8
	var looked, holding, done sync.WaitGroup
	looked.Add(users)
	holding.Add(users)
	missing, everyone := make(chan struct{}), make(chan struct{})
	go func() { looked.Wait(); close(missing) }()
	go func() { holding.Wait(); close(everyone) }()
	for range users {
		done.Go(func() {
			// Every user looks before any installs, so each finds the
			// entry missing.
			first := true
			valid := func(path string) bool {
				if first {
					first = false
					looked.Done()
					<-missing
				}
				return exists(path)
			}
			lease, err := store.Use(ctx, "entry", valid, write("payload"))
			holding.Done()
			if err != nil {
				t.Error(err)
				return
			}
			defer lease.Release()
			// Each user keeps its lease until every user has one.
			<-everyone
		})
	}
	done.Wait()
}

// An evicted entry takes its lock file with it, so a user that opened the
// file before the eviction holds a lock no later user sees. It starts over
// on the entry's new lock file instead of sharing the entry unseen.
func TestAUserOfAnEvictedEntrysLockFileStartsOver(t *testing.T) {
	store := At(t.TempDir())
	ctx := context.Background()
	path := filepath.Join(store.root, "entry")
	lease, err := store.Use(ctx, "entry", exists, write("first"))
	if err != nil {
		t.Fatal(err)
	}
	lease.Release()
	// A user opens the lock file, and a prune evicts the entry before the
	// user locks it.
	early, err := filelock.OpenExisting(path + lockSuffix)
	if err != nil {
		t.Fatal(err)
	}
	if total, err := Prune(0, store); err != nil || total != 0 || exists(path) || exists(path+lockSuffix) {
		t.Fatalf("after the eviction: %d bytes, %v; entry %t, lock file %t", total, err, exists(path), exists(path+lockSuffix))
	}
	// A later user installs the entry again and holds it.
	later, err := store.Use(ctx, "entry", exists, write("second"))
	if err != nil {
		t.Fatal(err)
	}
	installed := false
	stale, current, err := store.use(ctx, early, path, exists, func(string) error {
		installed = true
		return nil
	})
	if err != nil || current || stale.Path != "" || installed {
		t.Fatalf("the early user: current %t, lease %q, installed %t, %v", current, stale.Path, installed, err)
	}
	// Through the entry's lock file as it is now, the early user shares the
	// entry with the later one, and a prune sees them both.
	shared, err := store.Use(ctx, "entry", exists, write("third"))
	if err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(shared.Path); string(data) != "second" {
		t.Fatalf("shared %q", data)
	}
	later.Release()
	if total, err := Prune(0, store); err != nil || total == 0 || !exists(path) {
		t.Fatalf("while the early user holds the entry: %d bytes, %v; entry %t", total, err, exists(path))
	}
	shared.Release()
	if total, err := Prune(0, store); err != nil || total != 0 {
		t.Fatalf("after the last lease: %d bytes, %v", total, err)
	}
	if left, _ := os.ReadDir(store.root); len(left) != 0 {
		t.Fatalf("the empty store still holds %v", left)
	}
}

// A user gives up its shared lock before it installs, and a prune that finds
// the entry missing just then removes the lock file. The user that next has
// the file to itself installs nothing under it: another user installs under
// the entry's new lock file.
func TestAUserInstallsNothingUnderALockFileRemovedBetweenItsLocks(t *testing.T) {
	store := At(t.TempDir())
	path := filepath.Join(store.root, "entry")
	file, err := filelock.Open(path + lockSuffix)
	if err != nil {
		t.Fatal(err)
	}
	looks, installed := 0, false
	lease, current, err := store.use(context.Background(), file, path, func(string) bool {
		// The prune's removal lands between the user's two locks. Removing
		// the file during the look before them leaves what the user finds
		// when it locks again.
		if looks++; looks == 1 {
			if err := filelock.Remove(path + lockSuffix); err != nil {
				t.Error(err)
			}
		}
		return false
	}, func(string) error {
		installed = true
		return nil
	})
	if err != nil || current || lease.Path != "" || installed {
		t.Fatalf("current %t, lease %q, installed %t, %v", current, lease.Path, installed, err)
	}
}

// A prune that opened an entry's lock file before another prune removed it
// has the file to itself and the entry is not its to reclaim: a user is
// installing the entry under its new lock file.
func TestAPruneClaimsNothingThroughARemovedLockFile(t *testing.T) {
	store := At(t.TempDir())
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	path := filepath.Join(store.root, "entry")
	lease, err := store.Use(ctx, "entry", exists, write("first"))
	if err != nil {
		t.Fatal(err)
	}
	lease.Release()
	early, err := filelock.OpenExisting(path + lockSuffix)
	if err != nil {
		t.Fatal(err)
	}
	defer early.Close()
	if total, err := Prune(0, store); err != nil || total != 0 {
		t.Fatalf("the eviction: %d bytes, %v", total, err)
	}
	installing, finish, done := make(chan struct{}), make(chan struct{}), make(chan error, 1)
	go func() {
		lease, err := store.Use(ctx, "entry", exists, func(staging string) error {
			close(installing)
			<-finish
			return write("second")(staging)
		})
		if err == nil {
			lease.Release()
		}
		done <- err
	}()
	<-installing
	if held, err := claim(early, path); err != nil || held {
		t.Fatalf("the early prune: held %t, %v", held, err)
	}
	// A prune of the store as it is leaves the install alone.
	if _, err := Prune(0, store); err != nil || !exists(stagingPath(path)) {
		t.Fatalf("a prune during the install: %v; staging %t", err, exists(stagingPath(path)))
	}
	close(finish)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(path); string(data) != "second" {
		t.Fatalf("installed %q", data)
	}
}

// What an entry's users leave without content goes at the next prune: the
// lock file of an install that failed, and of a user that never installed.
func TestAPruneRemovesTheLockFilesOfEntriesWithoutContent(t *testing.T) {
	store := At(t.TempDir())
	ctx := context.Background()
	if _, err := store.Use(ctx, "failed", exists, func(string) error { return os.ErrDeadlineExceeded }); err == nil {
		t.Fatal("a failed install returned a lease")
	}
	held, err := store.Use(ctx, "held", exists, write("0123456789"))
	if err != nil {
		t.Fatal(err)
	}
	if total, err := Prune(0, store); err != nil || total == 0 {
		t.Fatalf("while one entry is held: %d bytes, %v", total, err)
	}
	if exists(filepath.Join(store.root, "failed"+lockSuffix)) || !exists(filepath.Join(store.root, "held"+lockSuffix)) {
		t.Fatal("the prune kept the failed install's lock file, or removed the held entry's")
	}
	held.Release()
	if total, err := Prune(0, store); err != nil || total != 0 {
		t.Fatalf("after the last lease: %d bytes, %v", total, err)
	}
	if left, _ := os.ReadDir(store.root); len(left) != 0 {
		t.Fatalf("the empty store still holds %v", left)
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
	// Every entry holds the same bytes, so occupies the same blocks.
	unit, err := diskSize(held.Path)
	if err != nil || unit == 0 {
		t.Fatalf("entry size %d, %v", unit, err)
	}
	total, err := Prune(2*unit, store)
	if err != nil {
		t.Fatal(err)
	}
	if total != 2*unit || !exists(filepath.Join(store.root, "oldest")) || exists(filepath.Join(store.root, "older")) {
		t.Fatalf("total %d; oldest %t older %t", total, exists(filepath.Join(store.root, "oldest")), exists(filepath.Join(store.root, "older")))
	}
	held.Release()
	if total, err = Prune(unit, store); err != nil || total != unit || exists(filepath.Join(store.root, "oldest")) {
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

// A user that can only reuse an entry holds what it finds through a prune,
// and what it does not find it leaves no trace of.
func TestFindLeasesWhatTheStoreHoldsAndInstallsNothing(t *testing.T) {
	store := At(t.TempDir())
	ctx := context.Background()
	if _, found, err := store.Find(ctx, "entry", exists); err != nil || found {
		t.Fatalf("an empty store: found %t, %v", found, err)
	}
	if left, _ := os.ReadDir(store.root); len(left) != 0 {
		t.Fatalf("looking for a missing entry left %v", left)
	}
	installed, err := store.Use(ctx, "entry", exists, write("payload"))
	if err != nil {
		t.Fatal(err)
	}
	installed.Release()
	old := time.Now().Add(-time.Hour)
	if err := os.Chtimes(installed.Path, old, old); err != nil {
		t.Fatal(err)
	}
	if _, found, err := store.Find(ctx, "entry", func(string) bool { return false }); err != nil || found {
		t.Fatalf("an entry its user rejects: found %t, %v", found, err)
	}
	if info, err := os.Stat(installed.Path); err != nil || !info.ModTime().Equal(old) {
		t.Fatalf("a rejected entry was replaced or counted as used: %v, %v", info, err)
	}
	lease, found, err := store.Find(ctx, "entry", exists)
	if err != nil || !found {
		t.Fatalf("an installed entry: found %t, %v", found, err)
	}
	if info, err := os.Stat(lease.Path); err != nil || !info.ModTime().After(old) {
		t.Fatalf("finding the entry did not count as a use: %v, %v", info, err)
	}
	if total, err := Prune(0, store); err != nil || total == 0 {
		t.Fatalf("a prune under the lease left %d bytes, %v", total, err)
	}
	if data, err := os.ReadFile(lease.Path); err != nil || string(data) != "payload" {
		t.Fatalf("the leased entry reads %q, %v", data, err)
	}
	lease.Release()
	if total, err := Prune(0, store); err != nil || total != 0 {
		t.Fatalf("after the lease: %d bytes, %v", total, err)
	}
	if _, found, err := store.Find(ctx, "entry", exists); err != nil || found {
		t.Fatalf("an evicted entry: found %t, %v", found, err)
	}
	if left, _ := os.ReadDir(store.root); len(left) != 0 {
		t.Fatalf("the empty store still holds %v", left)
	}
}

func TestDiscardRemovesAnEntryNoCommandUses(t *testing.T) {
	store := At(t.TempDir())
	ctx := context.Background()
	if gone, err := store.Discard("entry"); err != nil || !gone {
		t.Fatalf("an entry the store never held: gone %t, %v", gone, err)
	}
	if left, _ := os.ReadDir(store.root); len(left) != 0 {
		t.Fatalf("discarding a missing entry left %v", left)
	}
	lease, err := store.Use(ctx, "entry", exists, write("payload"))
	if err != nil {
		t.Fatal(err)
	}
	if gone, err := store.Discard("entry"); err != nil || gone {
		t.Fatalf("an entry in use: gone %t, %v", gone, err)
	}
	if data, err := os.ReadFile(lease.Path); err != nil || string(data) != "payload" {
		t.Fatalf("the leased entry reads %q, %v", data, err)
	}
	lease.Release()
	if gone, err := store.Discard("entry"); err != nil || !gone {
		t.Fatalf("an idle entry: gone %t, %v", gone, err)
	}
	if left, _ := os.ReadDir(store.root); len(left) != 0 {
		t.Fatalf("the empty store still holds %v", left)
	}
	// The next user installs it again.
	again, err := store.Use(ctx, "entry", exists, write("again"))
	if err != nil {
		t.Fatal(err)
	}
	defer again.Release()
	if data, err := os.ReadFile(again.Path); err != nil || string(data) != "again" {
		t.Fatalf("the entry installed after a discard reads %q, %v", data, err)
	}
}

// An entry that reached the store without a lock file is leased like any
// other, and a prune then waits for its user.
func TestFindLeasesAnEntryThatHasNoLockFile(t *testing.T) {
	store := At(t.TempDir())
	if err := os.WriteFile(filepath.Join(store.root, "entry"), []byte("payload"), 0600); err != nil {
		t.Fatal(err)
	}
	lease, found, err := store.Find(context.Background(), "entry", exists)
	if err != nil || !found {
		t.Fatalf("found %t, %v", found, err)
	}
	if total, err := Prune(0, store); err != nil || total == 0 || !exists(lease.Path) {
		t.Fatalf("a prune under the lease left %d bytes, %v", total, err)
	}
	lease.Release()
	if total, err := Prune(0, store); err != nil || total != 0 {
		t.Fatalf("after the lease: %d bytes, %v", total, err)
	}
}

// A user that waited for an eviction to finish holds the lock file of an
// entry that is gone: it finds nothing, and nothing it holds outlives it.
func TestFindReportsAnEntryEvictedWhileItWaited(t *testing.T) {
	store := At(t.TempDir())
	ctx := context.Background()
	installed, err := store.Use(ctx, "entry", exists, write("payload"))
	if err != nil {
		t.Fatal(err)
	}
	installed.Release()
	// The evictor holds the entry alone while the user arrives.
	evictor, held, err := alone(installed.Path)
	if err != nil || !held {
		t.Fatalf("claim the idle entry: %t, %v", held, err)
	}
	type outcome struct {
		found bool
		err   error
	}
	result := make(chan outcome, 1)
	go func() {
		lease, found, err := store.Find(ctx, "entry", exists)
		if found {
			lease.Release()
		}
		result <- outcome{found, err}
	}()
	select {
	case early := <-result:
		t.Fatalf("the user did not wait for the evictor: %+v", early)
	case <-time.After(150 * time.Millisecond):
	}
	if err := os.Remove(installed.Path); err != nil {
		t.Fatal(err)
	}
	if err := discard(installed.Path); err != nil {
		t.Fatal(err)
	}
	evictor.Close()
	if late := <-result; late.err != nil || late.found {
		t.Fatalf("after the eviction: %+v", late)
	}
	if left, _ := os.ReadDir(store.root); len(left) != 0 {
		t.Fatalf("the empty store still holds %v", left)
	}
}

// An isolated cache holds a command's content apart from the account's,
// while the account's root, where machine resources are held, stays.
func TestAnIsolatedCacheLeavesTheAccountsRoot(t *testing.T) {
	account := t.TempDir()
	t.Setenv("HOME", account)
	t.Setenv("XDG_CACHE_HOME", account)
	t.Setenv("LocalAppData", account)
	shared, err := Root()
	if err != nil {
		t.Fatal(err)
	}
	isolated := t.TempDir()
	t.Setenv(Isolated, isolated)
	if root, err := Root(); err != nil || root != isolated || root == shared {
		t.Fatalf("root %q, %v", root, err)
	}
	if root, err := AccountRoot(); err != nil || root != shared {
		t.Fatalf("account root %q, %v", root, err)
	}
	t.Setenv(Isolated, "relative")
	if _, err := Root(); err == nil {
		t.Fatal("accepted a relative cache")
	}
}

// TestMain lets the test binary stand in for a Collider process that holds
// an entry, or dies installing one.
func TestMain(m *testing.M) {
	if root := os.Getenv("CACHE_TEST_OWNER"); root != "" {
		store := At(root)
		ctx := context.Background()
		lease, err := store.Use(ctx, "held", exists, write("0123456789"))
		if err != nil {
			os.Exit(2)
		}
		// Only process death should release the file lock. Exercise file
		// finalization before telling the parent it is safe to prune.
		runtime.GC()
		_, _ = store.Use(ctx, "partial", exists, func(staging string) error {
			if err := os.WriteFile(staging, []byte("half"), 0600); err != nil {
				return err
			}
			os.Stdout.WriteString("ready\n")
			time.Sleep(time.Hour)
			return context.DeadlineExceeded
		})
		runtime.KeepAlive(lease)
		os.Exit(3)
	}
	if root := os.Getenv("CACHE_TEST_TESTATOR"); root != "" {
		lease, err := At(root).Use(context.Background(), "held", exists, write("0123456789"))
		if err != nil {
			os.Exit(2)
		}
		if err := lease.Bequeath(); err != nil {
			os.Exit(2)
		}
		// The heir is told nothing of the cache.
		_ = syscall.Exec(os.Args[0], os.Args, []string{"CACHE_TEST_HEIR=1"})
		os.Exit(3)
	}
	if os.Getenv("CACHE_TEST_HEIR") != "" {
		os.Stdout.WriteString("ready\n")
		time.Sleep(time.Hour)
		os.Exit(3)
	}
	os.Exit(m.Run())
}

// A lease its holder leaves to the program that replaces it lasts as long
// as that program does, which never heard of the cache.
func TestABequeathedLeaseEndsWithTheProgramThatReplacedItsHolder(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows replaces no process: the holder waits for the program it starts")
	}
	root := t.TempDir()
	store := At(root)
	heir := exec.Command(os.Args[0], "-test.run=^$")
	heir.Env = append(os.Environ(), "CACHE_TEST_TESTATOR="+root)
	stdout, err := heir.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := heir.Start(); err != nil {
		t.Fatal(err)
	}
	defer heir.Process.Kill()
	if line, err := bufio.NewReader(stdout).ReadString('\n'); err != nil || line != "ready\n" {
		t.Fatalf("heir: %q, %v", line, err)
	}
	held := filepath.Join(root, "held")
	if _, err := Prune(0, store); err != nil || !exists(held) {
		t.Fatalf("while the heir lives: %v; held %t", err, exists(held))
	}
	if err := heir.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	_ = heir.Wait()
	if total, err := Prune(0, store); err != nil || total != 0 || exists(held) {
		t.Fatalf("after the heir exited: total %d, %v; held %t", total, err, exists(held))
	}
}

// A killed owner's leases end with it: the entry it used and the staging it
// was installing become reclaimable, and the next user installs afresh.
func TestAKilledOwnersEntriesBecomeReclaimable(t *testing.T) {
	root := t.TempDir()
	store := At(root)
	owner := exec.Command(os.Args[0], "-test.run=^$")
	owner.Env = append(os.Environ(), "CACHE_TEST_OWNER="+root)
	stdout, err := owner.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := owner.Start(); err != nil {
		t.Fatal(err)
	}
	defer owner.Process.Kill()
	if line, err := bufio.NewReader(stdout).ReadString('\n'); err != nil || line != "ready\n" {
		t.Fatalf("owner: %q, %v", line, err)
	}
	staging := stagingPath(filepath.Join(root, "partial"))
	// The held entry stays, holding its blocks.
	if total, err := Prune(0, store); err != nil || total == 0 || !exists(staging) {
		t.Fatalf("while the owner lives: total %d, %v; staging %t", total, err, exists(staging))
	}
	if err := owner.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	_ = owner.Wait()
	if total, err := Prune(0, store); err != nil || total != 0 || exists(staging) || exists(filepath.Join(root, "held")) {
		t.Fatalf("after the owner died: total %d, %v; staging %t", total, err, exists(staging))
	}
	if left, _ := os.ReadDir(root); len(left) != 0 {
		t.Fatalf("after the owner died the store still holds %v", left)
	}
	lease, err := store.Use(context.Background(), "partial", exists, write("whole"))
	if err != nil {
		t.Fatal(err)
	}
	defer lease.Release()
	if data, _ := os.ReadFile(lease.Path); string(data) != "whole" {
		t.Fatalf("reinstalled %q", data)
	}
}

// Users, installers and prunes of the same few entries at once: a lease keeps
// its entry's bytes until it is released, however often a prune evicts around
// it; no prune fails on what another prune or an installer removes under it;
// and once nothing is leased a prune leaves the store empty.
func TestLeasesKeepTheirBytesWhilePrunesEvictAroundThem(t *testing.T) {
	store := At(t.TempDir())
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	const users, rounds, files = 8, 40, 24
	whole := func(path, content string) bool {
		for file := range files {
			data, err := os.ReadFile(filepath.Join(path, fmt.Sprint(file)))
			if err != nil || string(data) != content {
				return false
			}
		}
		return true
	}
	var stop atomic.Bool
	var pruning sync.WaitGroup
	for range 2 {
		pruning.Go(func() {
			for !stop.Load() {
				if _, err := Prune(0, store); err != nil {
					t.Errorf("prune: %v", err)
					return
				}
			}
		})
	}
	var using sync.WaitGroup
	for user := range users {
		using.Go(func() {
			for round := range rounds {
				name := fmt.Sprintf("entry-%d", (user+round)%3)
				lease, err := store.Use(ctx, name,
					func(path string) bool { return whole(path, name) },
					func(staging string) error {
						if err := os.Mkdir(staging, 0700); err != nil {
							return err
						}
						for file := range files {
							if err := os.WriteFile(filepath.Join(staging, fmt.Sprint(file)), []byte(name), 0600); err != nil {
								return err
							}
						}
						return nil
					})
				if err != nil {
					t.Errorf("use %s: %v", name, err)
					return
				}
				// The prunes get their turn between the two reads.
				runtime.Gosched()
				if !whole(lease.Path, name) {
					t.Errorf("%s lost its bytes while leased", name)
				}
				lease.Release()
			}
		})
	}
	using.Wait()
	stop.Store(true)
	pruning.Wait()
	if total, err := Prune(0, store); err != nil || total != 0 {
		t.Fatalf("after the last lease: %d bytes, %v", total, err)
	}
	left, err := os.ReadDir(store.root)
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range left {
		t.Errorf("the empty store still holds %s", item.Name())
	}
}

func TestSparseFilesCountTheirAllocatedBlocks(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("a Windows file is sparse only when its writer asks")
	}
	directory := t.TempDir()
	file, err := os.Create(filepath.Join(directory, "reserved"))
	if err != nil {
		t.Fatal(err)
	}
	// A store that reserves space ahead of its contents does this.
	if err := file.Truncate(8 << 30); err != nil {
		t.Fatal(err)
	}
	if _, err := file.WriteAt([]byte("held"), 0); err != nil {
		t.Fatal(err)
	}
	file.Close()
	size, err := diskSize(directory)
	if err != nil {
		t.Fatal(err)
	}
	if size == 0 || size >= 1<<20 {
		t.Fatalf("an 8 GiB sparse file holding 4 bytes occupies %d bytes", size)
	}
}

// An eviction that stops halfway leaves nothing under the entry's name, and
// the next prune removes what it left.
func TestAnInterruptedEvictionLeavesNoHalfOfAnEntry(t *testing.T) {
	store := At(t.TempDir())
	lease, err := store.Use(t.Context(), "entry", exists, func(staging string) error {
		return errors.Join(os.Mkdir(staging, 0700), os.WriteFile(filepath.Join(staging, "file"), []byte("held"), 0600))
	})
	if err != nil {
		t.Fatal(err)
	}
	lease.Release()
	// What a removal does first, and then its process dies.
	if err := os.Rename(lease.Path, stagingPath(lease.Path)); err != nil {
		t.Fatal(err)
	}
	if _, found, err := store.Find(t.Context(), "entry", exists); found || err != nil {
		t.Fatalf("found half an entry: %v", err)
	}
	if _, err := Prune(1<<30, store); err != nil {
		t.Fatal(err)
	}
	if left, err := os.ReadDir(store.root); err != nil || len(left) != 0 {
		t.Fatalf("the store still holds %v, %v", left, err)
	}
}

// An entry another program has open leaves whole or stays whole.
func TestAnEntryAnotherProgramReadsIsNeverHalfEvicted(t *testing.T) {
	store := At(t.TempDir())
	names := []string{"a", "b", "c"}
	lease, err := store.Use(t.Context(), "entry", exists, func(staging string) error {
		err := os.Mkdir(staging, 0700)
		for _, name := range names {
			err = errors.Join(err, os.WriteFile(filepath.Join(staging, name), []byte(name), 0600))
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	lease.Release()
	reading, err := os.Open(filepath.Join(lease.Path, "b"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := Prune(0, store); err != nil {
		t.Fatal(err)
	}
	if held, err := os.ReadDir(lease.Path); err == nil && len(held) != len(names) {
		t.Errorf("the entry holds %v", held)
	}
	reading.Close()
	if total, err := Prune(0, store); err != nil || total != 0 || exists(lease.Path) {
		t.Fatalf("once nothing reads it: %d bytes, %v", total, err)
	}
}
