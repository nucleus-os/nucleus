package filelock

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"golang.org/x/sys/windows"
)

// Open opens the file at path for reading and writing, creating it when
// absent. Windows renames and removes a file others have open only when
// each of them shared it for deletion, as Open does.
func Open(path string) (*os.File, error) { return open(path, windows.OPEN_ALWAYS) }

// OpenExisting opens the file at path for reading and writing, shared as
// Open shares it.
func OpenExisting(path string) (*os.File, error) { return open(path, windows.OPEN_EXISTING) }

func open(path string, disposition uint32) (*os.File, error) {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, &os.PathError{Op: "open", Path: path, Err: err}
	}
	handle, err := windows.CreateFile(name, windows.GENERIC_READ|windows.GENERIC_WRITE,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE,
		nil, disposition, windows.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return nil, &os.PathError{Op: "open", Path: path, Err: err}
	}
	return os.NewFile(uintptr(handle), path), nil
}

// Remove removes the file at path, held or not. The name is free at once:
// where a removed file keeps its name until its last holder closes it, as it
// does under Wine, that name is another, hidden one.
func Remove(path string) error {
	directory, name := filepath.Split(path)
	removed := fmt.Sprintf("%s.%s.%d-%d.removed", directory, name, os.Getpid(), time.Now().UnixNano())
	if err := os.Rename(path, removed); err != nil {
		return err
	}
	return os.Remove(removed)
}

// region is the byte a lock covers. A Windows lock keeps others from reading
// and writing what it covers, so it lies past any contents.
func region() *windows.Overlapped { return &windows.Overlapped{OffsetHigh: 1 << 30} }

// Try takes the lock at once or returns ErrHeld. It gives up the lock file
// already has, whether or not it takes the new one.
func Try(file *os.File, mode Mode) error {
	// A second lock would wait for the first even on one handle. Windows and
	// Wine name the lack of a first one differently.
	if err := Unlock(file); err != nil && !errors.Is(err, windows.ERROR_NOT_LOCKED) && !errors.Is(err, windows.ERROR_LOCK_VIOLATION) {
		return err
	}
	flags := uint32(windows.LOCKFILE_FAIL_IMMEDIATELY)
	if mode == Exclusive {
		flags |= windows.LOCKFILE_EXCLUSIVE_LOCK
	}
	err := windows.LockFileEx(windows.Handle(file.Fd()), flags, 0, 1, 0, region())
	if errors.Is(err, windows.ERROR_LOCK_VIOLATION) || errors.Is(err, windows.ERROR_IO_PENDING) {
		return ErrHeld
	}
	return err
}

// Unlock releases the lock and leaves file open. Closing file also releases
// it.
func Unlock(file *os.File) error {
	return windows.UnlockFileEx(windows.Handle(file.Fd()), 0, 1, 0, region())
}
