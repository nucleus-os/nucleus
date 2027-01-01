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
// of the host. On macOS the signed system volume stands in the trees'
// place, and on Windows the system's directories do, and a bind shows a path
// only where the host holds it.
type Root struct {
	// Trees are the roots of assembled trees, the lowest first. Where two
	// hold the same path the later one's entry is seen.
	Trees []string
	// Binds are host directories and files the command reads or writes,
	// in the order they are mounted.
	Binds []Bind
	// Network gives the command the host's network, name resolution and
	// certificate authorities. Acquisition alone sets it: a pinned tool
	// that fetches what its own pins verify.
	Network bool
	// Services are the Mach services a macOS command looks up, each with
	// its reason. A root reaches no other.
	Services []Service
}

// The host files a root with the network reads: acquisition trusts what
// the host trusts, as Collider's own downloads do.
var networkFiles = []string{"/etc/resolv.conf", "/etc/ssl/certs/ca-certificates.crt"}

// With returns a copy of the root that also holds binds, so one leased root
// serves actions that see different directories.
func (root Root) With(binds ...Bind) *Root {
	root.Binds = append(append([]Bind{}, root.Binds...), binds...)
	return &root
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
	flags := []string{"--unshare-all"}
	if root.Network {
		flags = append(flags, "--share-net")
	}
	flags = append(flags, "--die-with-parent", "--uid", fmt.Sprint(User), "--gid", fmt.Sprint(User), "--hostname", "bitmeadow")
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
		// The host's network files are mounted over an etc that can take
		// them: a temporary layer above the trees' own.
		writable := root.Network && directory == "etc"
		switch {
		case len(layers) == 0:
			flags = append(flags, "--dir", "/"+directory)
		case len(layers) == 1 && !writable:
			flags = append(flags, "--ro-bind", layers[0], "/"+directory)
		default:
			// Bubblewrap puts its first source at the bottom.
			for _, layer := range layers {
				flags = append(flags, "--overlay-src", layer)
			}
			if writable {
				flags = append(flags, "--tmp-overlay", "/"+directory)
			} else {
				flags = append(flags, "--ro-overlay", "/"+directory)
			}
		}
	}
	if root.Network {
		for _, file := range networkFiles {
			// The resolver's file is a link into a directory the root
			// does not hold. Bubblewrap names a file the host lacks.
			source, err := filepath.EvalSymlinks(file)
			if err != nil {
				source = file
			}
			flags = append(flags, "--ro-bind", source, file)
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
		if bind.Writable {
			flags = append(flags, "--bind", bind.Source, bind.Target)
		} else {
			flags = append(flags, "--ro-bind", bind.Source, bind.Target)
		}
	}
	return flags
}
