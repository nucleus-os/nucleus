package process

import (
	"errors"
	"fmt"
	"os/exec"
	"path/filepath"
)

// Windows has no mount namespace and no launcher that confines another
// program, so a root there is an AppContainer that Collider, started again,
// makes for the command. The system denies a container every file its access
// list does not name, and every network it holds no capability for. A bind
// names one path, because nothing can show a file at another.

// ContainerArgument, as Collider's first argument, makes it run the rest of
// its arguments in an AppContainer: Collider's main hands them to
// RunContained before any command runs.
const ContainerArgument = "--run-contained"

// The flags that precede the command of a contained run, each followed by
// the path it declares.
const (
	containerRead  = "--read"
	containerWrite = "--write"
)

// contain returns command wrapped in the Collider that contains it. A root
// no container realizes fails the command when it starts.
func (root Root) contain(command Command) *exec.Cmd {
	arguments, err := root.containerArguments()
	if err == nil && len(command.Mounts) > 0 {
		err = errors.New("a Windows root mounts nothing")
	}
	if err != nil {
		cmd := exec.Command(command.Path, command.Args...)
		cmd.Err = fmt.Errorf("contain %s: %w", command.Path, err)
		return cmd
	}
	arguments = append(append(arguments, "--", command.Path), command.Args...)
	return exec.Command(ownExecutable(), append([]string{ContainerArgument}, arguments...)...)
}

// containerArguments names each bind to the Collider that makes the
// container.
func (root Root) containerArguments() ([]string, error) {
	if len(root.Trees) > 0 {
		return nil, errors.New("a Windows root layers no trees")
	}
	if root.Network {
		return nil, errors.New("a Windows root reaches no network")
	}
	if len(root.Services) > 0 {
		return nil, errors.New("a Windows root names no Mach service")
	}
	var arguments []string
	for _, bind := range root.Binds {
		if filepath.Clean(bind.Source) != bind.Target {
			return nil, fmt.Errorf("a Windows root shows %s only where the host holds it, not at %s", bind.Source, bind.Target)
		}
		if !filepath.IsAbs(bind.Target) {
			return nil, fmt.Errorf("a root binds absolute paths, not %s", bind.Target)
		}
		flag := containerRead
		if bind.Writable {
			flag = containerWrite
		}
		arguments = append(arguments, flag, bind.Target)
	}
	return arguments, nil
}

// contained reads what containerArguments wrote: the binds, then the
// command.
func contained(arguments []string) ([]Bind, []string, error) {
	var binds []Bind
	for len(arguments) >= 2 {
		switch arguments[0] {
		case "--":
			return binds, arguments[1:], nil
		case containerRead, containerWrite:
			binds = append(binds, Bind{Source: arguments[1], Target: arguments[1], Writable: arguments[0] == containerWrite})
			arguments = arguments[2:]
		default:
			return nil, nil, fmt.Errorf("a contained run has no flag %s", arguments[0])
		}
	}
	return nil, nil, errors.New("a contained run names no command")
}
