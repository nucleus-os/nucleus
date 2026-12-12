// Package process describes the commands recipes run. Supervision lives in
// package supervise, so its changes leave recipe identities alone.
package process

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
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
	// WorkMount exposes a work directory at a stable path inside the
	// command's private mount namespace. Both directories must exist.
	WorkMount *Mount
	// DeviceEvents keeps an isolated command in the host's namespaces,
	// where it hears the kernel's and udev's device events, and off the
	// network through a seccomp filter on socket families instead of a
	// network namespace of its own. Inside bwrap's user namespace udev's
	// events never arrive: their sender's credentials do not map.
	DeviceEvents bool
	// OwnTemporary gives an isolated command a /tmp of its own, as its
	// network namespace gives it its own abstract sockets. Names a program
	// claims there for the whole machine, such as an X server's display
	// lock, then belong to the command alone, so commands that run at once
	// never take each other's. The command still sees its directory, its
	// executable and its TMPDIR when they lie under /tmp. A command with
	// DeviceEvents stays in the host's namespaces and keeps the host's.
	OwnTemporary bool
	// Delegated runs the command as a transient service of the user's
	// systemd manager, with the service's cgroup delegated to it: what a
	// Nucleus session needs to own its processes. The service runs the
	// command in its sandbox with exactly its environment, directory, and
	// standard streams, and systemd-run reports its exit status and stops
	// it when stopped itself.
	Delegated bool
	// Succeeds lists exit statuses besides zero that mean the command
	// succeeded.
	Succeeds []int
}

// Mount binds a host directory into a command's filesystem.
type Mount struct {
	Source, Target string
}

// Exec returns the command ready to start, wrapped in its network isolation.
func (command Command) Exec() *exec.Cmd {
	cmd := exec.Command(command.Path, command.Args...)
	switch {
	case command.Isolated && command.DeviceEvents:
		cmd = exec.Command(socketFilterExecutable(), append([]string{SocketFilterArgument, command.Path}, command.Args...)...)
	case command.Isolated && command.OwnTemporary:
		cmd = exec.Command("bwrap", append(append(command.ownTemporary(), command.Path), command.Args...)...)
	case command.Isolated && command.WorkMount != nil:
		mount := command.WorkMount
		args := slices.Clone(isolation[:len(isolation)-1])
		args = append(args, "--bind", mount.Source, mount.Target, "--", command.Path)
		cmd = exec.Command("bwrap", append(args, command.Args...)...)
	case command.Isolated:
		cmd = exec.Command("bwrap", isolatedArgs(command.Path, command.Args)...)
	}
	cmd.Dir = command.Dir
	cmd.Env = slices.Clone(command.Env)
	if command.Delegated {
		cmd = delegated(cmd)
	}
	return cmd
}

// delegated wraps cmd in a delegated transient service of the user's
// systemd manager. The service starts from the manager's environment, which
// carries the developer's desktop, so env -i gives the command exactly its
// own; systemd-run itself reaches the manager through Collider's.
func delegated(cmd *exec.Cmd) *exec.Cmd {
	args := []string{"--user", "--quiet", "--collect", "--wait", "--pipe",
		"--expand-environment=no", "--property=Delegate=yes"}
	if cmd.Dir != "" {
		args = append(args, "--working-directory="+cmd.Dir)
	}
	args = append(args, "--", "env", "-i")
	args = append(args, cmd.Env...)
	args = append(args, cmd.Args...)
	wrapped := exec.Command("systemd-run", args...)
	wrapped.Args[len(wrapped.Args)-len(cmd.Args)] = cmd.Path
	wrapped.Dir = cmd.Dir
	wrapped.Env = os.Environ()
	return wrapped
}

// isolation runs a command in a new network namespace with the host's
// filesystem. Linux builds without declared network access run inside it.
var isolation = []string{"--dev-bind", "/", "/", "--unshare-net", "--die-with-parent", "--"}

// temporary is where programs keep temporary files and machine-wide names.
const temporary = "/tmp"

// ownTemporary is the isolation with an empty /tmp, in which the command's
// own paths under the host's /tmp are still the host's.
func (command Command) ownTemporary() []string {
	args := slices.Clone(isolation[:len(isolation)-1])
	args = append(args, "--tmpfs", temporary)
	kept := []string{command.Dir, filepath.Dir(command.Path)}
	for _, variable := range command.Env {
		if directory, ok := strings.CutPrefix(variable, "TMPDIR="); ok {
			kept = append(kept, directory)
		}
	}
	slices.Sort(kept)
	for _, path := range slices.Compact(kept) {
		if strings.HasPrefix(path, temporary+"/") {
			args = append(args, "--bind", path, path)
		}
	}
	return append(args, "--")
}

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
