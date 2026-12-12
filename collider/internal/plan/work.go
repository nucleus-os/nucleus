package plan

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"syscall"
)

// claimWork returns the directory one resolution of workspace keeps its
// local outputs in, and what gives the directory up.
//
// A compiler writes the paths it was given into what it produces, so the
// directory is the same for every resolution a checkout runs alone: a clean
// build then writes the bytes the last one wrote, and what consumes them
// keeps its key. Resolutions that overlap in one checkout each take the
// lowest directory no other holds, by a lock the kernel drops with the
// process, and whatever an interrupted resolution left in a directory goes
// when the next one claims it.
func claimWork(workspace string) (string, func(), error) {
	root := filepath.Join(workspace, ".nucleus", "work")
	if err := os.MkdirAll(root, 0700); err != nil {
		return "", nil, err
	}
	for slot := 0; ; slot++ {
		directory := filepath.Join(root, strconv.Itoa(slot))
		lock, err := os.OpenFile(directory+".lock", os.O_CREATE|os.O_RDWR, 0600)
		if err != nil {
			return "", nil, err
		}
		err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if errors.Is(err, syscall.EWOULDBLOCK) {
			lock.Close()
			continue
		}
		if err == nil {
			if err = os.RemoveAll(directory); err == nil {
				err = os.Mkdir(directory, 0700)
			}
		}
		if err != nil {
			lock.Close()
			return "", nil, fmt.Errorf("claim %s: %w", directory, err)
		}
		return directory, func() { lock.Close() }, nil
	}
}
