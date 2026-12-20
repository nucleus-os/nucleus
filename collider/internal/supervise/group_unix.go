//go:build unix

package supervise

import (
	"errors"
	"os/exec"
	"runtime"
	"syscall"
)

// group is a command and what it starts: a process group it leads.
type group struct{ cmd *exec.Cmd }

func newGroup(cmd *exec.Cmd) *group {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	return &group{cmd}
}

func (g *group) start() error { return g.cmd.Start() }

// terminate asks every process of the group to end.
func (g *group) terminate() error { return g.signal(syscall.SIGTERM) }

// kill ends every process of the group.
func (g *group) kill() error { return g.signal(syscall.SIGKILL) }

func (g *group) signal(signal syscall.Signal) error {
	err := syscall.Kill(-g.cmd.Process.Pid, signal)
	if errors.Is(err, syscall.ESRCH) {
		return nil
	}
	return err
}

// peakKB is the largest resident set of any one process the command waited
// for, once it ended.
func (g *group) peakKB() int64 {
	if g.cmd.ProcessState == nil {
		return 0
	}
	resources, ok := g.cmd.ProcessState.SysUsage().(*syscall.Rusage)
	if !ok {
		return 0
	}
	if runtime.GOOS == "darwin" {
		// Darwin counts bytes where Linux counts kilobytes.
		return int64(resources.Maxrss) / 1024
	}
	return int64(resources.Maxrss)
}

func (g *group) close() {}
