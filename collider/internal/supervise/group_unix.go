//go:build unix

package supervise

import (
	"errors"
	"fmt"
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

func (g *group) start() error {
	if err := adoptOrphans(); err != nil {
		return fmt.Errorf("adopt what commands leave behind: %w", err)
	}
	return g.cmd.Start()
}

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

// used is what the command's processes used, once it ended: those it waited
// for, and those of its sandbox that it left behind.
func (g *group) used() Usage {
	state := g.cmd.ProcessState
	if state == nil {
		return Usage{}
	}
	usage := adopted(g.cmd.Process.Pid)
	usage.User += state.UserTime()
	usage.System += state.SystemTime()
	if resources, ok := state.SysUsage().(*syscall.Rusage); ok {
		peak := int64(resources.Maxrss)
		if runtime.GOOS == "darwin" {
			// Darwin counts bytes where Linux counts kilobytes.
			peak /= 1024
		}
		usage.MaxResidentKB = max(usage.MaxResidentKB, peak)
	}
	return usage
}

func (g *group) close() {}
