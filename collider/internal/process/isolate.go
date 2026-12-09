package process

import (
	"context"
	"os/exec"
	"slices"
)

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
