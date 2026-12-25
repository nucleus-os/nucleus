package supervise

import (
	"errors"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// adoptOrphans has the kernel hand this process what its commands leave
// running or unreaped, in place of the user's service manager. Bubblewrap
// ends when the command in its namespace does and never waits for the
// namespace's first process, so the time and memory of everything a root ran
// would otherwise reach nobody.
var adoptOrphans = sync.OnceValue(func() error {
	return unix.Prctl(unix.PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0)
})

// sandboxGrace bounds the wait for a sandbox whose leader ended. The kernel
// kills the namespace with its leader, so only a stuck process takes long.
const sandboxGrace = time.Second

// adopted reaps the processes of leader's group that this process adopted
// once leader ended, and returns what they and their children used.
func adopted(leader int) Usage {
	var used Usage
	for deadline := time.Now().Add(sandboxGrace); ; {
		var status syscall.WaitStatus
		var resources syscall.Rusage
		pid, err := syscall.Wait4(-leader, &status, syscall.WNOHANG, &resources)
		switch {
		case errors.Is(err, syscall.EINTR):
		case err != nil:
			// The group has no process left to wait for.
			return used
		case pid == 0 && time.Now().After(deadline):
			return used
		case pid == 0:
			time.Sleep(time.Millisecond)
		default:
			used.User += time.Duration(resources.Utime.Nano())
			used.System += time.Duration(resources.Stime.Nano())
			used.MaxResidentKB = max(used.MaxResidentKB, int64(resources.Maxrss))
		}
	}
}
