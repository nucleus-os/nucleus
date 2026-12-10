// Package process describes the commands recipes run. Supervision lives in
// package supervise, so its changes leave recipe identities alone.
package process

import (
	"context"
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
	// Succeeds lists exit statuses besides zero that mean the command
	// succeeded.
	Succeeds []int
}

// Exec returns the command ready to start, wrapped in its network isolation.
func (command Command) Exec() *exec.Cmd {
	cmd := exec.Command(command.Path, command.Args...)
	if command.Isolated {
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
