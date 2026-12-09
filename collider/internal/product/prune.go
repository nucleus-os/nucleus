package product

import (
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"syscall"
	"time"
)

const payloadCacheBudget int64 = 4 << 30

type cachedEntry struct {
	name string
	size int64
	used time.Time
}

// prunePayloads keeps the freshest idle payloads within the budget. Lock
// files persist, so admission and eviction always coordinate on one inode.
func prunePayloads(root string, budget int64) error {
	entries, err := os.ReadDir(root)
	if err != nil {
		return err
	}
	var candidates []cachedEntry
	var total int64
	for _, entry := range entries {
		name := entry.Name()
		if len(name) != 64 {
			continue
		}
		if _, err := hex.DecodeString(name); err != nil {
			continue
		}
		info, err := entry.Info()
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		if info.Mode().IsRegular() {
			total += info.Size()
			candidates = append(candidates, cachedEntry{name, info.Size(), info.ModTime()})
		}
	}
	slices.SortStableFunc(candidates, func(left, right cachedEntry) int {
		return left.used.Compare(right.used)
	})
	for _, entry := range candidates {
		if total <= budget {
			break
		}
		removed, err := evictPayload(filepath.Join(root, entry.name), entry)
		if err != nil {
			return err
		}
		if removed {
			total -= entry.size
		}
	}
	return nil
}

func evictPayload(blob string, candidate cachedEntry) (bool, error) {
	lease, err := os.OpenFile(blob+".lock", os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return false, err
	}
	defer lease.Close()
	err = syscall.Flock(int(lease.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
	if errors.Is(err, syscall.EWOULDBLOCK) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	info, err := os.Lstat(blob)
	if errors.Is(err, os.ErrNotExist) {
		return true, nil
	}
	if err != nil {
		return false, err
	}
	if !info.Mode().IsRegular() || !info.ModTime().Equal(candidate.used) || info.Size() != candidate.size {
		return false, nil
	}
	err = os.Remove(blob)
	return err == nil, err
}
