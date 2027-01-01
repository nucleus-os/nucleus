// Package linux runs a compile on a Linux host, in a root made of the
// environment trees its plan names, where the checkout is read-only and the
// task's directory is not.
package linux

import (
	"bytes"
	"context"
	"fmt"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// modules is where a root mounts the module cache.
const modules = "/var/cache/swift-modules"

// Run executes plan in directory.
func Run(ctx context.Context, env *task.Env, directory string, plan compile.Plan) (map[string]string, error) {
	root := &process.Root{}
	var trees []string
	for _, layer := range plan.Layers {
		tree, err := env.Environment(ctx, layer)
		if err != nil {
			return nil, err
		}
		trees, root.Trees = append(trees, layer), append(root.Trees, tree)
	}
	for _, mount := range plan.Mounts {
		tree, err := env.Environment(ctx, mount.Tree)
		if err != nil {
			return nil, err
		}
		trees, root.Binds = append(trees, mount.Tree), append(root.Binds, process.Bind{Source: tree, Target: mount.Target})
	}
	root.Read(env.Workspace).Write(directory)
	for _, bind := range plan.Binds {
		root.Binds = append(root.Binds, process.Bind{Source: filepath.Join(env.Workspace, bind.Source), Target: bind.Target})
	}
	return compile.Run(ctx, env, directory, plan, compile.Host{
		Root: root,
		Compiler: func(context.Context) ([]byte, error) {
			// The trees hold the compiler and every header it reads.
			var identity []byte
			for _, tree := range trees {
				digest, err := env.Declared(tree)
				if err != nil {
					return nil, err
				}
				identity = append(append(identity, digest...), 0)
			}
			return identity, nil
		},
		ShowModules: func(directory string) string {
			root.Binds = append(root.Binds, process.Bind{Source: directory, Target: modules, Writable: true})
			return modules
		},
		PackageFlags: PackageFlags,
	})
}

// PackageFlags asks pkg-config, which run starts, for the compiler flags of
// the system library name.
func PackageFlags(run func(path string, args ...string) process.Command, name string) ([]string, error) {
	command := run("/usr/bin/pkg-config", "--cflags", name).Exec()
	var stderr bytes.Buffer
	command.Stderr = &stderr
	output, err := command.Output()
	if err != nil {
		return nil, fmt.Errorf("pkg-config --cflags %s: %w: %s", name, err, stderr.String())
	}
	return strings.Fields(string(output)), nil
}
