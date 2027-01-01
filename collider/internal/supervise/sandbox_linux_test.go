package supervise

import (
	"errors"
	"os"
	"os/exec"
	"syscall"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
)

// The host stands in for the root's tree and lends it this test program,
// which works in a namespace that bubblewrap leaves without waiting for it.
func TestUsageCountsWhatRanInARoot(t *testing.T) {
	if _, err := exec.LookPath("bwrap"); err != nil {
		t.Skip("bubblewrap is not installed")
	}
	command := child("report")
	command.Isolated, command.Dir = true, "/"
	command.Root = (&process.Root{Trees: []string{"/"}}).Read(os.Args[0])
	accounted(t, command)
	// Nothing the root ran stays behind as this process's child.
	if pid, err := syscall.Wait4(-1, nil, syscall.WNOHANG, nil); !errors.Is(err, syscall.ECHILD) {
		t.Errorf("a process of the root is unreaped: %d, %v", pid, err)
	}
}
