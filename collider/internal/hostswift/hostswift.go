// Package hostswift runs the pinned Swift toolchain of whichever host a
// portable recipe finds itself on, so a task whose output names nothing of
// its host, as a source generator's does, needs no role.
package hostswift

import (
	"context"
	"fmt"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Reads makes t portable. It keys on both hosts' declared toolchains, so
// every host derives one key and a change to either toolchain runs the task
// again.
func Reads(t task.Task) task.Task {
	inputs := t.Inputs
	t.Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
		resolved, err := inputs(ctx, env)
		if err != nil {
			return resolved, err
		}
		if resolved.Tools == nil {
			resolved.Tools = map[string]string{}
		}
		resolved.Tools["xcode"] = env.Baseline.MacOS.Xcode
		return resolved, nil
	}
	return linuxroot.Compile.Reads(t)
}

// Toolchain is one host's Swift toolchain, in the root its programs run in.
type Toolchain struct {
	root      *process.Root
	variables []string
	find      func(program string) (string, error)
}

// Open returns this host's pinned toolchain for actions that read the
// checkout and write directory and writable.
func Open(ctx context.Context, env *task.Env, directory string, writable ...string) (*Toolchain, error) {
	host, err := role.Host()
	if err != nil {
		return nil, err
	}
	var toolchain Toolchain
	switch host {
	case role.Linux:
		if toolchain.root, err = linuxroot.Compile.Root(ctx, env); err != nil {
			return nil, err
		}
		toolchain.variables = linuxroot.SwiftVariables()
		toolchain.find = func(program string) (string, error) {
			return filepath.Join(linuxroot.SwiftBin, program), nil
		}
	case role.MacOS:
		xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
		if err != nil {
			return nil, err
		}
		if toolchain.root, toolchain.variables, err = xcode.Action(directory); err != nil {
			return nil, err
		}
		toolchain.find = xcode.Tool
	default:
		return nil, fmt.Errorf("the Swift toolchain of %s runs no portable recipe", host)
	}
	// Both directories lie inside the checkout, so their binds follow its.
	toolchain.root.Read(env.Workspace).Write(append(writable, directory)...)
	return &toolchain, nil
}

// Command runs a program of the toolchain, such as swiftc or clang, in
// directory.
func (toolchain *Toolchain) Command(directory, program string, args ...string) (process.Command, error) {
	path, err := toolchain.find(program)
	return toolchain.Run(directory, path, args...), err
}

// Run runs the program at path, one the toolchain built or the system's, in
// the toolchain's root.
func (toolchain *Toolchain) Run(directory, path string, args ...string) process.Command {
	return process.Command{
		Path: path, Args: args, Dir: directory, Env: toolchain.variables, Isolated: true, Root: toolchain.root,
	}
}
