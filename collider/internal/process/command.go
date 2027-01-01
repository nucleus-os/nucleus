// Package process describes the commands recipes run. Supervision lives in
// package supervise, so its changes leave recipe identities alone.
package process

import (
	"os"
	"os/exec"
	"runtime"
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
	// Mounts apply in order inside a private mount namespace.
	Mounts []Mount
	// Root runs an isolated command in a filesystem of its own in place of
	// the host's: on Linux layered from environment trees, and on macOS and
	// Windows the host's own files that a profile or a container leaves
	// visible.
	Root *Root
	// Report names the command in the kernel's reports of what a macOS
	// root denied it, so a failure reads its own denials. The supervisor
	// sets it.
	Report string
	// DeviceEvents keeps an isolated command in the host's namespaces,
	// where it hears the kernel's and udev's device events, and off the
	// network through a seccomp filter on socket families instead of a
	// network namespace of its own. Inside bwrap's user namespace udev's
	// events never arrive: their sender's credentials do not map.
	DeviceEvents bool
	// Delegated runs the command as a transient service of the user's
	// systemd manager, with the service's cgroup delegated to it: what a
	// Bitmeadow session needs to own its processes. The service runs the
	// command in its sandbox with exactly its environment, directory, and
	// standard streams, and systemd-run reports its exit status and stops
	// it when stopped itself.
	Delegated bool
	// Succeeds lists exit statuses besides zero that mean the command
	// succeeded.
	Succeeds []int
}

// Mount binds a host directory into a command's filesystem. An empty
// source creates a private tmpfs at the target.
type Mount struct {
	Source, Target string
}

// Exec returns the command ready to start, wrapped in its network isolation.
func (command Command) Exec() *exec.Cmd {
	cmd := exec.Command(command.Path, command.Args...)
	directory := command.Dir
	switch {
	case command.Isolated && command.DeviceEvents:
		cmd = exec.Command(ownExecutable(), append([]string{SocketFilterArgument, command.Path}, command.Args...)...)
	case command.Isolated && command.Root != nil && runtime.GOOS == "darwin":
		cmd = command.Root.confine(command)
	case command.Isolated && command.Root != nil && runtime.GOOS == "windows":
		cmd = command.Root.contain(command)
	case command.Isolated && command.Root != nil:
		flags := command.Root.flags()
		for _, mount := range command.Mounts {
			if mount.Source == "" {
				flags = append(flags, "--tmpfs", mount.Target)
			} else {
				flags = append(flags, "--bind", mount.Source, mount.Target)
			}
		}
		// The directory is a path of the root, which the host may not
		// hold. Bubblewrap falls back to another when the one it was
		// started in is not in the root; naming it makes that an error.
		if command.Dir != "" {
			flags = append(flags, "--chdir", command.Dir)
			directory = ""
		}
		cmd = exec.Command("bwrap", append(append(flags, "--", command.Path), command.Args...)...)
	case command.Isolated:
		cmd = exec.Command("bwrap", isolatedArgs(command.Path, command.Args, command.Mounts)...)
	}
	cmd.Dir = directory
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
var isolation = []string{"--dev-bind", "/", "/", "--unshare-net", "--die-with-parent"}

func isolatedArgs(name string, args []string, mounts []Mount) []string {
	flags := slices.Clone(isolation)
	for _, mount := range mounts {
		if mount.Source == "" {
			flags = append(flags, "--tmpfs", mount.Target)
		} else {
			flags = append(flags, "--bind", mount.Source, mount.Target)
		}
	}
	return append(append(flags, "--", name), args...)
}

// SocketFilterArgument, as Collider's first argument, makes it run the rest
// of its arguments under the socket filter: Collider's main hands them to
// RunSocketFiltered before any command runs.
const SocketFilterArgument = "--run-socket-filtered"

// ownExecutable is the running Collider, which confines a command itself.
func ownExecutable() string {
	executable, err := os.Executable()
	if err != nil {
		// The exec then fails naming the missing executable.
		return "collider"
	}
	return executable
}
