//go:build unix

package filelock

import (
	"errors"
	"os"
	"syscall"
)

// Open opens the file at path for reading and writing, creating it when
// absent.
func Open(path string) (*os.File, error) {
	return os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
}

// OpenExisting opens the file at path for reading and writing.
func OpenExisting(path string) (*os.File, error) {
	return os.OpenFile(path, os.O_RDWR, 0)
}

// Remove removes the file at path, held or not. The name is free at once.
func Remove(path string) error { return os.Remove(path) }

// Try takes the lock at once or returns ErrHeld. It gives up the lock file
// already has, whether or not it takes the new one.
func Try(file *os.File, mode Mode) error {
	how := syscall.LOCK_SH
	if mode == Exclusive {
		how = syscall.LOCK_EX
	}
	err := syscall.Flock(int(file.Fd()), how|syscall.LOCK_NB)
	if errors.Is(err, syscall.EWOULDBLOCK) {
		return ErrHeld
	}
	return err
}

// Unlock releases the lock and leaves file open. Closing file also releases
// it.
func Unlock(file *os.File) error {
	return syscall.Flock(int(file.Fd()), syscall.LOCK_UN)
}
