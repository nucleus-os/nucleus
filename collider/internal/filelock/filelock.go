// Package filelock takes whole-file locks that the kernel releases when the
// process holding them ends. Files opened with Open can be renamed and
// removed while they are held, on every host.
package filelock

import (
	"context"
	"errors"
	"os"
	"time"
)

// Mode is how a lock is held.
type Mode int

const (
	// Shared locks a file beside others that share it.
	Shared Mode = iota
	// Exclusive locks a file alone.
	Exclusive
)

// ErrHeld reports that another holder keeps the lock from being taken.
var ErrHeld = errors.New("the file is locked")

const interval = 50 * time.Millisecond

// Lock takes the lock, waiting while another holder keeps it until ctx ends.
func Lock(ctx context.Context, file *os.File, mode Mode) error {
	err := Try(file, mode)
	if !errors.Is(err, ErrHeld) {
		return err
	}
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-ticker.C:
		}
		if err := Try(file, mode); !errors.Is(err, ErrHeld) {
			return err
		}
	}
}
