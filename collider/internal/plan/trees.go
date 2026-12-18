package plan

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"

	digest "github.com/opencontainers/go-digest"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

// extractedBudget is the allocated bytes a checkout keeps of the product
// trees it extracted.
const extractedBudget int64 = 32 << 30

// Extracted trees have stable checkout paths. Keep one shared lease
// through Session.Close, including commands that use the environment
// after resolution. Retaining a descriptor per digest can exhaust the
// Mac's open file limit during a full build.
type treeLease struct {
	once sync.Once
	lock *os.File
	err  error
}

func (l *treeLease) acquire(root string) error {
	l.once.Do(func() {
		if l.err = os.MkdirAll(root, 0755); l.err != nil {
			return
		}
		file, err := os.OpenFile(root+".lock", os.O_CREATE|os.O_RDWR, 0600)
		if err != nil {
			l.err = err
			return
		}
		if l.err = syscall.Flock(int(file.Fd()), syscall.LOCK_SH); l.err != nil {
			file.Close()
			return
		}
		l.lock = file
	})
	return l.err
}

// Only the last reader can reclaim trees. A new reader that acquires
// the lock first takes responsibility for the next sweep. A killed
// extractor drops its lease and leaves only its staging directory.
func (l *treeLease) close(budget int64) error {
	if l.lock == nil {
		return nil
	}
	defer l.lock.Close()
	fd := int(l.lock.Fd())
	if err := syscall.Flock(fd, syscall.LOCK_UN); err != nil {
		return err
	}
	if err := syscall.Flock(fd, syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) {
			return nil
		}
		return err
	}
	root := strings.TrimSuffix(l.lock.Name(), ".lock")
	entries, _, err := cache.Entries(cache.At(root))
	if err != nil {
		return err
	}
	var retained int64
	// Entries are sorted oldest first. Charge only trees we own.
	var trees []cache.Entry
	for _, entry := range entries {
		name, suffix, staging := strings.Cut(filepath.Base(entry.Path), ".partial-")
		if digest.Digest("sha256:"+name).Validate() != nil {
			continue
		}
		if staging {
			// Only MkdirTemp's decimal suffix belongs to us.
			if suffix == "" || strings.Trim(suffix, "0123456789") != "" {
				continue
			}
			if err := os.RemoveAll(entry.Path); err != nil {
				return err
			}
			continue
		}
		retained += entry.Size
		trees = append(trees, entry)
	}
	for _, tree := range trees {
		if retained <= budget {
			break
		}
		if err := os.RemoveAll(tree.Path); err != nil {
			return err
		}
		retained -= tree.Size
	}
	return nil
}
