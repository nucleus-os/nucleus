//go:build unix

package cache

import (
	"fmt"
	"io/fs"
	"os"
	"syscall"

	"golang.org/x/sys/unix"
)

// bequeath keeps file open in the program that replaces this process.
func bequeath(file *os.File) error {
	_, err := unix.FcntlInt(file.Fd(), unix.F_SETFD, 0)
	return err
}

// allocatedSize is the storage the file at path occupies.
func allocatedSize(_ string, info fs.FileInfo) (int64, error) {
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return 0, fmt.Errorf("%s: no block count", info.Name())
	}
	// Stat_t counts 512-byte blocks on Darwin and Linux alike.
	return int64(stat.Blocks) * 512, nil
}

// busy reports whether err says that a file was open elsewhere, which keeps
// nothing from happening to it here.
func busy(error) bool { return false }
