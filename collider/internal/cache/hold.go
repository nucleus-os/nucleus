package cache

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

// Hold takes the machine resource name, such as the test seat, for one run
// among every command of this account, whichever checkout it runs in, and
// returns what releases it. It calls busy once if another run holds the
// resource, then waits until that run releases it or ends, or ctx ends. The
// lock file stays, so every holder coordinates on one inode.
func Hold(ctx context.Context, name string, busy func()) (func(), error) {
	// The account's directory, whatever store the command uses: a resource
	// is the machine's.
	root, err := account()
	if err != nil {
		return nil, err
	}
	if name == "" || strings.ContainsAny(name, `/\`) || strings.HasPrefix(name, ".") {
		return nil, fmt.Errorf("invalid resource name %q", name)
	}
	directory := filepath.Join(root, "holds")
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nil, err
	}
	file, err := os.OpenFile(filepath.Join(directory, name+lockSuffix), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	err = syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
	if errors.Is(err, syscall.EWOULDBLOCK) {
		busy()
		err = flock(ctx, file, syscall.LOCK_EX)
	}
	if err != nil {
		file.Close()
		return nil, fmt.Errorf("hold %s: %w", name, err)
	}
	return func() { file.Close() }, nil
}
