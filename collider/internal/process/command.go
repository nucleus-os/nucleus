// Package process describes the commands recipes run. Supervision lives in
// package supervise, so its changes leave recipe identities alone.
package process

import (
	"context"
	"os"
	"os/exec"
	"slices"
)

// Command is one process a recipe runs.
type Command struct {
	Path        string
	Args        []string
	Dir         string
	Env         []string
	Interactive bool
	// Isolated runs the command without network access.
	Isolated bool
	// DeviceEvents keeps an isolated command in the host's namespaces,
	// where it hears the kernel's and udev's device events, and off the
	// network through a seccomp filter on socket families instead of a
	// network namespace of its own. Inside bwrap's user namespace udev's
	// events never arrive: their sender's credentials do not map.
	DeviceEvents bool
	// Succeeds lists exit statuses besides zero that mean the command
	// succeeded.
	Succeeds []int
}

// Exec returns the command ready to start, wrapped in its network isolation.
func (command Command) Exec() *exec.Cmd {
	cmd := exec.Command(command.Path, command.Args...)
	switch {
	case command.Isolated && command.DeviceEvents:
		cmd = exec.Command(socketFilterExecutable(), append([]string{SocketFilterArgument, command.Path}, command.Args...)...)
	case command.Isolated:
		cmd = exec.Command("bwrap", isolatedArgs(command.Path, command.Args)...)
	}
	cmd.Dir = command.Dir
	cmd.Env = slices.Clone(command.Env)
	return cmd
}

// isolation runs a command in a new network namespace with the host's
// filesystem. Linux builds without declared network access run inside it.
var isolation = []string{"--dev-bind", "/", "/", "--unshare-net", "--die-with-parent", "--"}

// Isolated returns an offline command for a Go action that starts its own
// subprocesses.
func Isolated(ctx context.Context, name string, args ...string) *exec.Cmd {
	return exec.CommandContext(ctx, "bwrap", isolatedArgs(name, args)...)
}

func isolatedArgs(name string, args []string) []string {
	return append(append(slices.Clone(isolation), name), args...)
}

// SocketFilterArgument, as Collider's first argument, makes it run the rest
// of its arguments under the socket filter: Collider's main hands them to
// RunSocketFiltered before any command runs.
const SocketFilterArgument = "--run-socket-filtered"

// socketFilterExecutable is the running Collider, which installs the filter.
func socketFilterExecutable() string {
	executable, err := os.Executable()
	if err != nil {
		// The exec then fails naming the missing executable.
		return "collider"
	}
	return executable
}
