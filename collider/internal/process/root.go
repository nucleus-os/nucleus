package process

import (
	"fmt"
	"os"
	"path/filepath"
)

// The account a command runs as inside a root, which the runtime tree's
// passwd and group files name, and its home directory there.
const (
	User = 1000
	Home = "/home/build"
)

// Root is the filesystem one command runs in: its usr and etc layered from
// environment trees, the host directories bound into it, and nothing else
// of the host. It has no network.
type Root struct {
	// Trees are the roots of assembled trees, the lowest first. Where two
	// hold the same path the later one's entry is seen.
	Trees []string
	// Binds are host directories and files the command reads or writes,
	// in the order they are mounted.
	Binds []Bind
}

// Bind makes a host path visible at Target.
type Bind struct {
	Source, Target string
	Writable       bool
}

// Read shows host paths in the root, read-only, each at its own path. A
// compiler is told where a checkout is and maps that prefix out of what it
// writes, so a path that reaches no output keeps its name.
func (root *Root) Read(paths ...string) *Root {
	for _, path := range paths {
		root.Binds = append(root.Binds, Bind{Source: path, Target: filepath.Clean(path)})
	}
	return root
}

// Write shows host directories in the root, writable, each at its own
// path. A later bind covers an earlier one, so a writable directory inside
// a read-only one comes after it.
func (root *Root) Write(directories ...string) *Root {
	for _, directory := range directories {
		root.Binds = append(root.Binds, Bind{Source: directory, Target: filepath.Clean(directory), Writable: true})
	}
	return root
}

// merged are the top-level directories Ubuntu keeps under /usr and reaches
// through links.
var merged = []string{"bin", "sbin", "lib", "lib32", "lib64", "libx32"}

// flags returns the bubblewrap arguments that build the root. The host's
// bubblewrap starts the command: Ubuntu grants unprivileged user namespaces
// to that program by its path.
func (root Root) flags() []string {
	flags := []string{"--unshare-all", "--die-with-parent", "--uid", fmt.Sprint(User), "--gid", fmt.Sprint(User), "--hostname", "nucleus"}
	for _, directory := range []string{"usr", "etc"} {
		var layers []string
		for _, tree := range root.Trees {
			layer := filepath.Join(tree, directory)
			// A tree without an etc adds none. One without a usr is no
			// tree, and bubblewrap names the missing path.
			if info, err := os.Stat(layer); directory == "usr" || (err == nil && info.IsDir()) {
				layers = append(layers, layer)
			}
		}
		switch len(layers) {
		case 0:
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
		for _, tree := range root.Trees {
			if _, err := os.Lstat(filepath.Join(tree, "usr", directory)); err == nil {
				flags = append(flags, "--symlink", "usr/"+directory, "/"+directory)
				break
			}
		}
	}
	flags = append(flags, "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--tmpfs", Home)
	for _, bind := range root.Binds {
		flag := "--ro-bind"
		if bind.Writable {
			flag = "--bind"
		}
		flags = append(flags, flag, bind.Source, bind.Target)
	}
	return flags
}
