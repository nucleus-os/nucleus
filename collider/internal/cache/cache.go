// Package cache is the account cache every checkout of this user shares:
// downloads, Git mirrors, each toolchain's module cache, product payloads,
// the local results that name them, and installed SDKs, each entry named by
// its content or its key. An entry is installed and evicted under an exclusive kernel lock
// on its lock file and used under a shared one, so reclamation never removes
// an entry a command is installing or reading, including between its lookup
// and its use. Idle entries are reclaimed in least-recently-used order
// toward one byte budget for the whole cache, and an entry's lock file goes
// with it, so the cache holds nothing for an entry it no longer has.
package cache

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/filelock"
)

// Budget is the account cache's byte budget: 32 GiB for what commands fetch
// and build, and beside it what the Linux environment's trees take
// extracted on the host that holds them. A role installed on the host
// never counted against the budget, and a tree every build reads is never
// the least recently used, so without that share the trees would take it
// from the products. The Android emulator has a share for the same reason.
const Budget int64 = 32<<30 + environments + emulator

// Sections are the cache's content stores.
var Sections = []string{"android-tools", "downloads", "environments", "git", "module-cache", "products", "results", "swift-android-sdk"}

// lockSuffix names an entry's lock file. The file lasts as long as the entry,
// its staging or a holder does: whoever holds it alone and finds neither
// entry nor staging removes it. A user that opened the file before that
// would hold a lock nobody else can see, so everyone who takes the lock
// confirms that the name still leads to the file it locked, and starts over
// on the entry's new file when it does not. Admission and eviction therefore
// always coordinate on one inode.
const (
	lockSuffix    = ".lock"
	stagingSuffix = ".install"
)

// Isolated names the environment variable that points a command at a cache
// of its own instead of the account's: a measurement's cold or controlled
// store, which leaves the cache every checkout shares untouched. Machine
// resources stay arbitrated by the account, since an isolated store is
// still on the same machine.
const Isolated = "COLLIDER_CACHE"

// Root is the cache directory: the account's, or the isolated one.
func Root() (string, error) {
	if isolated := os.Getenv(Isolated); isolated != "" {
		if !filepath.IsAbs(isolated) {
			return "", fmt.Errorf("%s must be an absolute path, not %q", Isolated, isolated)
		}
		return filepath.Clean(isolated), nil
	}
	return AccountRoot()
}

// AccountRoot is the account cache directory, whatever store the command
// uses.
func AccountRoot() (string, error) {
	account, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	if runtime.GOOS == "darwin" {
		return filepath.Join(account, "Bitmeadow", "Collider"), nil
	}
	return filepath.Join(account, "bitmeadow", "collider"), nil
}

// Store is one section of the account cache.
type Store struct{ root string }

// Open returns the named section of the account cache.
func Open(section string) (Store, error) {
	root, err := Root()
	if err != nil {
		return Store{}, err
	}
	return At(filepath.Join(root, section)), nil
}

// At returns a store rooted at directory.
func At(directory string) Store { return Store{root: directory} }

// Lease holds an entry in use; reclamation skips it until Release.
type Lease struct {
	// Path is the entry's file or directory.
	Path string
	file *os.File
}

// Release ends the lease.
func (l Lease) Release() { l.file.Close() }

// Bequeath leaves the lease to the program that replaces this process: its
// descriptor stays open across exec, so the lease ends when that program
// exits. A command that becomes a program the entry holds calls it first.
func (l Lease) Bequeath() error {
	return bequeath(l.file)
}

// Use leases the entry name, installing it first when valid reports it
// absent or damaged. install receives a staging path beside the entry and
// fills it; the store renames it into place, so a completed entry appears
// atomically. Use touches the entry, recording it as recently used.
func (s Store) Use(ctx context.Context, name string, valid func(path string) bool, install func(staging string) error) (Lease, error) {
	path, err := s.entry(name)
	if err != nil {
		return Lease{}, err
	}
	if err := os.MkdirAll(s.root, 0700); err != nil {
		return Lease{}, err
	}
	for {
		file, err := filelock.Open(path + lockSuffix)
		if err != nil {
			return Lease{}, err
		}
		lease, current, err := s.use(ctx, file, path, valid, install)
		if err != nil || current {
			return lease, err
		}
	}
}

// Find leases the entry name when the store holds it and valid accepts it,
// and reports whether it did. It installs nothing: a user that can only
// reuse an entry learns that it is gone, and keeps what it found until
// Release. An entry another user is installing is not there yet. Find
// touches the entry it leases.
func (s Store) Find(ctx context.Context, name string, valid func(path string) bool) (Lease, bool, error) {
	path, err := s.entry(name)
	if err != nil {
		return Lease{}, false, err
	}
	for {
		// Nothing to lease leaves nothing behind, not even a lock file.
		if _, err := os.Lstat(path); errors.Is(err, fs.ErrNotExist) {
			return Lease{}, false, nil
		} else if err != nil {
			return Lease{}, false, err
		}
		file, err := filelock.Open(path + lockSuffix)
		if err != nil {
			return Lease{}, false, err
		}
		if err := filelock.Lock(ctx, file, filelock.Shared); err != nil {
			file.Close()
			return Lease{}, false, err
		}
		// A prune that evicted the entry took this file with it.
		if !names(path, file) {
			file.Close()
			continue
		}
		if !valid(path) {
			file.Close()
			return Lease{}, false, nil
		}
		now := time.Now()
		_ = os.Chtimes(path, now, now)
		return Lease{Path: path, file: file}, true, nil
	}
}

// Discard removes the entry name with its lock file, and reports whether
// the store holds it no longer. It leaves an entry a command uses or
// installs. What discards an entry knows that nothing reads it again: a
// budget evicts the rest, least recently used first.
func (s Store) Discard(name string) (bool, error) {
	path, err := s.entry(name)
	if err != nil {
		return false, err
	}
	// Nothing to remove leaves nothing behind, not even a lock file.
	if _, err := os.Lstat(path); errors.Is(err, fs.ErrNotExist) {
		return true, nil
	} else if err != nil {
		return false, err
	}
	file, held, err := alone(path)
	if err != nil || !held {
		return false, err
	}
	defer file.Close()
	return remove(path)
}

// entry is the path of the entry name.
func (s Store) entry(name string) (string, error) {
	if name == "" || strings.ContainsAny(name, `/\`) || strings.HasPrefix(name, ".") {
		return "", fmt.Errorf("invalid cache entry name %q", name)
	}
	return filepath.Join(s.root, name), nil
}

// use leases the entry at path through its lock file, which the caller
// opened and use closes unless it returns the lease. It reports false,
// without a lease, when file is the entry's lock file no longer: a prune
// evicted the entry and removed the file after the caller opened it, so a
// lock on it excludes nobody, and the caller opens the entry's new file.
func (s Store) use(ctx context.Context, file *os.File, path string, valid func(path string) bool, install func(staging string) error) (Lease, bool, error) {
	for {
		// A shared lease suffices to use a valid entry.
		if err := filelock.Lock(ctx, file, filelock.Shared); err != nil {
			file.Close()
			return Lease{}, false, err
		}
		if !names(path, file) {
			file.Close()
			return Lease{}, false, nil
		}
		if valid(path) {
			now := time.Now()
			_ = os.Chtimes(path, now, now)
			return Lease{Path: path, file: file}, true, nil
		}
		// Installing needs the entry to itself. Two users that both found
		// it invalid would deadlock converting their shared locks, so the
		// shared lock goes first, and the entry is checked again once held
		// exclusively: another user may have installed it meanwhile.
		if err := filelock.Unlock(file); err != nil {
			file.Close()
			return Lease{}, false, err
		}
		installing, err := installer(ctx, file)
		if err != nil {
			file.Close()
			return Lease{}, false, err
		}
		// Nobody held the file between the two locks, so a prune may have
		// taken it away with the entry it found missing.
		if !names(path, file) {
			file.Close()
			return Lease{}, false, nil
		}
		if installing && !valid(path) {
			if err := s.install(path, install); err != nil {
				file.Close()
				return Lease{}, false, err
			}
		}
	}
}

// names reports whether the entry at path still has file as its lock file.
// It holds while the caller keeps a lock on file: only a holder of the
// entry's lock file removes it, and only when it holds the file alone.
func names(path string, file *os.File) bool {
	held, err := file.Stat()
	if err != nil {
		return false
	}
	named, err := os.Stat(path + lockSuffix)
	return err == nil && os.SameFile(held, named)
}

// installer waits until file is this user's alone, to install its entry, or
// until other users share it, and reports which. Users share an entry once
// one of them has installed it, and they may hold it for as long as they
// use it, with new users joining all the while: a user that waited for the
// entry to itself would wait for a moment when nobody uses it. It holds
// file exclusively when it reports true and shared when false; the caller
// checks the entry again either way.
func installer(ctx context.Context, file *os.File) (bool, error) {
	ticker := time.NewTicker(50 * time.Millisecond)
	defer ticker.Stop()
	for {
		err := filelock.Try(file, filelock.Exclusive)
		if err == nil {
			return true, nil
		}
		if !errors.Is(err, filelock.ErrHeld) {
			return false, err
		}
		// Whoever holds the entry is installing it or using it. The wait
		// comes before sharing it, so users that share an entry none of
		// them finds valid take turns asking for it alone.
		select {
		case <-ctx.Done():
			return false, ctx.Err()
		case <-ticker.C:
		}
		err = filelock.Try(file, filelock.Shared)
		if err == nil {
			return false, nil
		}
		if !errors.Is(err, filelock.ErrHeld) {
			return false, err
		}
	}
}

// install stages an entry beside it and renames it into place. The caller
// holds the entry exclusively, so its staging path is its own; an installer
// that died left it behind, and the next installer or prune removes it.
func (s Store) install(path string, install func(string) error) error {
	staging := stagingPath(path)
	for _, left := range []string{path, staging} {
		if err := settle(func() error { return os.RemoveAll(left) }); err != nil {
			return err
		}
	}
	if err := os.Mkdir(staging, 0700); err != nil {
		return err
	}
	defer os.RemoveAll(staging)
	entry := filepath.Join(staging, "entry")
	if err := install(entry); err != nil {
		return err
	}
	return settle(func() error { return os.Rename(entry, path) })
}

// settle retries what another program keeps from happening by having a file
// open for a moment, as Windows lets one that measures or scans it do.
func settle(act func() error) error {
	const patience, pause = 10 * time.Second, 10 * time.Millisecond
	deadline := time.Now().Add(patience)
	for {
		err := act()
		if !busy(err) || time.Now().After(deadline) {
			return err
		}
		time.Sleep(pause)
	}
}

// Entry is one cached entry, as prune sees it.
type Entry struct {
	Path string
	Size int64
	Used time.Time
}

// Entries lists the stores' entries, least recently used first.
func Entries(stores ...Store) ([]Entry, int64, error) {
	var entries []Entry
	var total int64
	for _, store := range stores {
		listing, err := os.ReadDir(store.root)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, 0, err
		}
		for _, item := range listing {
			name := item.Name()
			if strings.HasPrefix(name, ".") || strings.HasSuffix(name, lockSuffix) {
				continue
			}
			path := filepath.Join(store.root, name)
			info, err := os.Lstat(path)
			if errors.Is(err, fs.ErrNotExist) {
				continue
			}
			if err != nil {
				return nil, 0, err
			}
			// Another prune evicts an entry, and an installer replaces a
			// damaged one, while this listing measures it.
			size, err := diskSize(path)
			if errors.Is(err, fs.ErrNotExist) || busy(err) {
				continue
			}
			if err != nil {
				return nil, 0, err
			}
			total += size
			entries = append(entries, Entry{path, size, info.ModTime()})
		}
	}
	slices.SortStableFunc(entries, func(left, right Entry) int { return left.Used.Compare(right.Used) })
	return entries, total, nil
}

func stagingPath(path string) string {
	return filepath.Join(filepath.Dir(path), "."+filepath.Base(path)+stagingSuffix)
}

// Prune reclaims idle entries of the stores, least recently used first,
// until they fit budget, and what an entry's users left behind with nothing
// to use. An entry in use is skipped; a later prune reclaims it once its
// users finish. It returns the bytes the stores still hold.
func Prune(budget int64, stores ...Store) (int64, error) {
	for _, store := range stores {
		if err := store.reclaimAbandoned(); err != nil {
			return 0, err
		}
	}
	entries, total, err := Entries(stores...)
	if err != nil {
		return 0, err
	}
	for _, entry := range entries {
		if total <= budget {
			break
		}
		removed, err := evict(entry)
		if err != nil {
			return total, err
		}
		if removed {
			total -= entry.Size
		}
	}
	return total, nil
}

// Account returns every section of the account cache.
func Account() ([]Store, error) {
	root, err := Root()
	if err != nil {
		return nil, err
	}
	stores := make([]Store, len(Sections))
	for i, section := range Sections {
		stores[i] = At(filepath.Join(root, section))
	}
	return stores, nil
}

// evict removes an idle entry as it was listed, with its lock file, and
// reports whether the entry is gone.
func evict(entry Entry) (bool, error) {
	file, held, err := alone(entry.Path)
	if err != nil || !held {
		return false, err
	}
	defer file.Close()
	// A user that touched the entry after listing keeps it.
	info, err := os.Lstat(entry.Path)
	if errors.Is(err, fs.ErrNotExist) {
		return true, discard(entry.Path)
	}
	if err != nil {
		return false, err
	}
	if !info.ModTime().Equal(entry.Used) {
		return false, nil
	}
	return remove(entry.Path)
}

// remove takes the entry at path away with its lock file and reports whether
// it is gone. The caller holds the entry alone. The entry leaves its name
// whole before its files go, so nobody finds half of one, however the removal
// ends: what it leaves behind is staging, which the next prune removes.
func remove(path string) (bool, error) {
	staging := stagingPath(path)
	err := os.RemoveAll(staging)
	if err == nil {
		err = os.Rename(path, staging)
	}
	if busy(err) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if err := discard(path); err != nil && !busy(err) {
		return true, err
	}
	return true, nil
}

// alone takes the lock file of the entry at path for the caller alone,
// without waiting, and reports whether it did: not while a command installs
// or uses the entry. The caller closes the file it is given.
func alone(path string) (*os.File, bool, error) {
	file, err := filelock.Open(path + lockSuffix)
	if err != nil {
		return nil, false, err
	}
	held, err := claim(file, path)
	if !held {
		file.Close()
		return nil, false, err
	}
	return file, true, nil
}

// claim takes file, the lock file of the entry at path as its caller opened
// it, for the caller alone without waiting, and reports whether it did. A
// file another prune removed since locks nothing, however alone its holder
// is: the entry's users coordinate on its new one.
func claim(file *os.File, path string) (bool, error) {
	err := filelock.Try(file, filelock.Exclusive)
	if errors.Is(err, filelock.ErrHeld) {
		return false, nil
	}
	return err == nil && names(path, file), err
}

// discard removes what remains of an entry that has no content: the staging
// of an installer that died, and the lock file. The caller holds the lock
// file alone.
func discard(path string) error {
	if err := os.RemoveAll(stagingPath(path)); err != nil {
		return err
	}
	if err := filelock.Remove(path + lockSuffix); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

// diskSize is the storage path's files occupy: their allocated blocks, not
// their lengths, which a sparse file exceeds many times over. A file that
// goes while path is measured counts for nothing: a leased module cache
// changes under its compiler. Path itself gone is the error the walk met.
func diskSize(path string) (int64, error) {
	var size int64
	err := filepath.WalkDir(path, func(file string, entry fs.DirEntry, err error) error {
		if errors.Is(err, fs.ErrNotExist) && file != path {
			return nil
		}
		if err != nil {
			return err
		}
		if entry.Type().IsRegular() {
			info, err := entry.Info()
			if errors.Is(err, fs.ErrNotExist) {
				return nil
			}
			if err != nil {
				return err
			}
			allocated, err := allocatedSize(file, info)
			if errors.Is(err, fs.ErrNotExist) {
				return nil
			}
			if err != nil {
				return err
			}
			size += allocated
		}
		return nil
	})
	return size, err
}

// reclaimAbandoned removes what the store holds for entries nobody holds and
// that have no content: the staging an installer that died left, and the
// lock file a failed install, a killed installer or a user that never
// installed left alone.
func (s Store) reclaimAbandoned() error {
	listing, err := os.ReadDir(s.root)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	seen := map[string]bool{}
	for _, item := range listing {
		name := item.Name()
		staging := false
		if staged, ok := strings.CutSuffix(name, stagingSuffix); ok && strings.HasPrefix(staged, ".") {
			name, staging = strings.TrimPrefix(staged, "."), true
		} else if name, ok = strings.CutSuffix(name, lockSuffix); !ok {
			continue
		}
		path := filepath.Join(s.root, name)
		if seen[path] {
			continue
		}
		seen[path] = true
		// An entry with content and no staging keeps its lock file.
		if _, err := os.Lstat(path); err == nil && !staging {
			continue
		}
		file, held, err := alone(path)
		if err != nil {
			return err
		}
		if !held {
			continue
		}
		// Held alone, so no installer is filling the staging, and the entry
		// is looked at again: an installer may have finished since.
		if _, err = os.Lstat(path); errors.Is(err, fs.ErrNotExist) {
			err = discard(path)
		} else if err == nil {
			err = os.RemoveAll(stagingPath(path))
		}
		file.Close()
		// What another program has open stays for the next prune.
		if err != nil && !busy(err) {
			return err
		}
	}
	return nil
}
