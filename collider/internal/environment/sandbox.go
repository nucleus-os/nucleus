package environment

import (
	"fmt"
	"os"
	"path/filepath"
)

// The account an action runs as inside a sandbox, which the runtime tree's
// passwd and group files name, and its home directory there.
const (
	User = 1000
	Home = "/home/build"
)

// Sandbox is the filesystem one action runs in: the root's usr and etc
// layered from trees, the host directories bound into it, and nothing else
// of the host. It has no network.
type Sandbox struct {
	// Trees are the roots of assembled trees, the lowest first. Where two
	// hold the same path the later one's entry is seen.
	Trees []string
	// Binds are host directories and files the action reads or writes, in
	// the order they are mounted.
	Binds []Bind
	// Scratch are directories that start empty and are discarded with the
	// sandbox, beside /tmp and the home directory.
	Scratch []string
	// Directory is where the command starts.
	Directory string
}

// Bind makes a host path visible at Target.
type Bind struct {
	Source, Target string
	Writable       bool
}

// Command returns the bubblewrap arguments that run a command in the
// sandbox. The host's bubblewrap starts it: Ubuntu grants unprivileged user
// namespaces to that program by its path.
func (sandbox Sandbox) Command(name string, args ...string) ([]string, error) {
	flags := []string{"--unshare-all", "--die-with-parent", "--uid", fmt.Sprint(User), "--gid", fmt.Sprint(User), "--hostname", "nucleus"}
	for _, directory := range []string{"usr", "etc"} {
		var layers []string
		for _, tree := range sandbox.Trees {
			layer := filepath.Join(tree, directory)
			if info, err := os.Stat(layer); err == nil && info.IsDir() {
				layers = append(layers, layer)
			} else if directory == "usr" {
				return nil, fmt.Errorf("environment tree %s holds no usr directory", tree)
			}
		}
		switch len(layers) {
		case 0:
			if directory == "usr" {
				return nil, fmt.Errorf("a sandbox needs at least one environment tree")
			}
			flags = append(flags, "--dir", "/"+directory)
		case 1:
			flags = append(flags, "--ro-bind", layers[0], "/"+directory)
		default:
			// Bubblewrap puts its first source at the bottom.
			for _, layer := range layers {
				flags = append(flags, "--overlay-src", layer)
			}
			flags = append(flags, "--ro-overlay", "/"+directory)
		}
	}
	for _, directory := range merged {
		for _, tree := range sandbox.Trees {
			if _, err := os.Lstat(filepath.Join(tree, "usr", directory)); err == nil {
				flags = append(flags, "--symlink", "usr/"+directory, "/"+directory)
				break
			}
		}
	}
	flags = append(flags, "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--tmpfs", Home)
	for _, directory := range sandbox.Scratch {
		flags = append(flags, "--tmpfs", directory)
	}
	for _, bind := range sandbox.Binds {
		if _, err := os.Lstat(bind.Source); err != nil {
			return nil, fmt.Errorf("the sandbox binds %s, which is missing: %w", bind.Source, err)
		}
		flag := "--ro-bind"
		if bind.Writable {
			flag = "--bind"
		}
		flags = append(flags, flag, bind.Source, bind.Target)
	}
	if sandbox.Directory != "" {
		flags = append(flags, "--chdir", sandbox.Directory)
	}
	return append(append(flags, "--", name), args...), nil
}
