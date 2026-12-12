// Package cache is the account cache every checkout of this user shares:
// downloads, Git mirrors, each toolchain's module cache, product payloads,
// and installed SDKs, each entry named by its content. An entry is installed and evicted under an exclusive kernel lock
// on its lock file and used under a shared one, so reclamation never removes
// an entry a command is installing or reading, including between its lookup
// and its use. Idle entries are reclaimed in least-recently-used order
// toward one byte budget for the whole cache.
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
	"syscall"
	"time"
)

// Budget is the account cache's byte budget.
const Budget int64 = 32 << 30

// Sections are the cache's content stores.
var Sections = []string{"downloads", "git", "module-cache", "products", "swift-android-sdk"}

// lockSuffix names an entry's lock file, which persists so admission and
// eviction always coordinate on one inode.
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
	return account()
}

// account is the account cache directory.
func account() (string, error) {
	account, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	if runtime.GOOS == "darwin" {
		return filepath.Join(account, "Nucleus", "Collider"), nil
	}
	return filepath.Join(account, "nucleus", "collider"), nil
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

// Use leases the entry name, installing it first when valid reports it
// absent or damaged. install receives a staging path beside the entry and
// fills it; the store renames it into place, so a completed entry appears
// atomically. Use touches the entry, recording it as recently used.
func (s Store) Use(ctx context.Context, name string, valid func(path string) bool, install func(staging string) error) (Lease, error) {
	if name == "" || strings.ContainsAny(name, `/\`) || strings.HasPrefix(name, ".") {
		return Lease{}, fmt.Errorf("invalid cache entry name %q", name)
	}
	if err := os.MkdirAll(s.root, 0700); err != nil {
		return Lease{}, err
	}
	path := filepath.Join(s.root, name)
	file, err := os.OpenFile(path+lockSuffix, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return Lease{}, err
	}
	for {
		// A shared lease suffices to use a valid entry.
		if err := flock(ctx, file, syscall.LOCK_SH); err != nil {
			file.Close()
			return Lease{}, err
		}
		if valid(path) {
			now := time.Now()
			_ = os.Chtimes(path, now, now)
			return Lease{Path: path, file: file}, nil
		}
		// Installing needs the entry to itself. Two users that both found
		// it invalid would deadlock converting their shared locks, so the
		// shared lock goes first, and the entry is checked again once held
		// exclusively: another user may have installed it meanwhile.
		if err := syscall.Flock(int(file.Fd()), syscall.LOCK_UN); err != nil {
			file.Close()
			return Lease{}, err
		}
		installing, err := installer(ctx, file)
		if err != nil {
			file.Close()
			return Lease{}, err
		}
		if installing && !valid(path) {
			if err := s.install(path, install); err != nil {
				file.Close()
				return Lease{}, err
			}
		}
	}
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
		err := syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return true, nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) {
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
		err = syscall.Flock(int(file.Fd()), syscall.LOCK_SH|syscall.LOCK_NB)
		if err == nil {
			return false, nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			return false, err
		}
	}
}

// install stages an entry beside it and renames it into place. The caller
// holds the entry exclusively, so its staging path is its own; an installer
// that died left it behind, and the next installer or prune removes it.
func (s Store) install(path string, install func(string) error) error {
	if err := os.RemoveAll(path); err != nil {
		return err
	}
	staging := stagingPath(path)
	if err := os.RemoveAll(staging); err != nil {
		return err
	}
	if err := os.Mkdir(staging, 0700); err != nil {
		return err
	}
	defer os.RemoveAll(staging)
	entry := filepath.Join(staging, "entry")
	if err := install(entry); err != nil {
		return err
	}
	return os.Rename(entry, path)
}

// flock takes how on file, waiting without blocking a signal or the
// context's cancellation.
func flock(ctx context.Context, file *os.File, how int) error {
	ticker := time.NewTicker(50 * time.Millisecond)
	defer ticker.Stop()
	for {
		err := syscall.Flock(int(file.Fd()), how|syscall.LOCK_NB)
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			return err
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-ticker.C:
		}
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
			size, err := diskSize(path)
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
// until they fit budget, and the staging an installer that died left behind.
// An entry in use is skipped; a later prune reclaims it once its users
// finish. It returns the bytes the stores still hold.
func Prune(budget int64, stores ...Store) (int64, error) {
	for _, store := range stores {
		if err := store.reclaimStaging(); err != nil {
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

func evict(entry Entry) (bool, error) {
	file, err := os.OpenFile(entry.Path+lockSuffix, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return false, err
	}
	defer file.Close()
	err = syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
	if errors.Is(err, syscall.EWOULDBLOCK) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	// A user that touched the entry after listing keeps it.
	info, err := os.Lstat(entry.Path)
	if errors.Is(err, fs.ErrNotExist) {
		return true, nil
	}
	if err != nil {
		return false, err
	}
	if !info.ModTime().Equal(entry.Used) {
		return false, nil
	}
	return true, os.RemoveAll(entry.Path)
}

// diskSize is the storage path's files occupy: their allocated blocks, not
// their lengths, which a sparse file exceeds many times over.
func diskSize(path string) (int64, error) {
	var size int64
	err := filepath.WalkDir(path, func(_ string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if entry.Type().IsRegular() {
			info, err := entry.Info()
			if err != nil {
				return err
			}
			stat, ok := info.Sys().(*syscall.Stat_t)
			if !ok {
				return fmt.Errorf("%s: no block count", entry.Name())
			}
			// Stat_t counts 512-byte blocks on Darwin and Linux alike.
			size += int64(stat.Blocks) * 512
		}
		return nil
	})
	return size, err
}

// reclaimStaging removes the staging of every entry no installer holds.
func (s Store) reclaimStaging() error {
	listing, err := os.ReadDir(s.root)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, item := range listing {
		name, ok := strings.CutSuffix(item.Name(), stagingSuffix)
		if !ok || !strings.HasPrefix(name, ".") {
			continue
		}
		path := filepath.Join(s.root, strings.TrimPrefix(name, "."))
		file, err := os.OpenFile(path+lockSuffix, os.O_CREATE|os.O_RDWR, 0600)
		if err != nil {
			return err
		}
		err = syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			err = os.RemoveAll(stagingPath(path))
		} else if errors.Is(err, syscall.EWOULDBLOCK) {
			err = nil
		}
		file.Close()
		if err != nil {
			return err
		}
	}
	return nil
}
