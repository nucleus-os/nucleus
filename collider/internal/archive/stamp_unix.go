//go:build unix

package archive

import (
	"io/fs"
	"time"

	"golang.org/x/sys/unix"
)

// stampEntry gives the entry at path, and never what a link leads to, the
// modification time at.
func stampEntry(path string, at time.Time) error {
	stamp := unix.NsecToTimespec(at.UnixNano())
	if err := unix.UtimesNanoAt(unix.AT_FDCWD, path, []unix.Timespec{stamp, stamp}, unix.AT_SYMLINK_NOFOLLOW); err != nil {
		return &fs.PathError{Op: "utimensat", Path: path, Err: err}
	}
	return nil
}
