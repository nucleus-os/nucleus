// Package webtools runs the pinned browser compilers in a fixed offline workspace.
package webtools

import (
	"context"
	"fmt"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
)

// Node is the JavaScript runtime Emscripten's tools run under, in the
// workspace's root.
const Node = "/usr/bin/node"

// Reads gives a task that opens a workspace its environment: the trees
// Emscripten's Python and Node come from, which the task keys on beside
// the pinned compilers its recipe names.
func Reads(t task.Task) task.Task { return linuxroot.Web.Reads(t) }

// Workspace is a task's directory as the browser compilers see it: the
// checkout read-only at /repo, the directory writable at /work, and each
// product the task mounts at a path of its own. The paths are the same on
// every host, so nothing a compiler records names this one.
type Workspace struct {
	Dir, Root, Name string
	env             *task.Env
	ctx             context.Context
	root            *process.Root
	step            int
}

// Open builds the workspace's root and unpacks Emscripten and inputs into
// the directory.
func Open(ctx context.Context, env *task.Env, dir, name string, inputs ...websdk.Input) (*Workspace, error) {
	root, err := linuxroot.Web.Root(ctx, env)
	if err != nil {
		return nil, err
	}
	root.Binds = append(root.Binds, process.Bind{Source: env.Workspace, Target: "/repo"}, process.Bind{Source: dir, Target: "/work", Writable: true})
	w := &Workspace{Dir: dir, Root: env.Workspace, Name: name, env: env, ctx: ctx, root: root}
	var actions []task.Action
	for i, input := range append([]websdk.Input{websdk.Emscripten}, inputs...) {
		file, release, err := input.Open(ctx, env.Workspace)
		if err != nil {
			return nil, err
		}
		defer release()
		archive := fmt.Sprintf("/input%d", i)
		actions = append(actions, task.Action{Name: fmt.Sprintf("%s.tool%d", name, i), Class: task.Acquire, Command: process.Command{
			Path: "/usr/bin/tar", Args: []string{"-xf", archive}, Dir: "/work", Env: []string{"PATH=/usr/bin"}, Isolated: true,
			Root: root.With(process.Bind{Source: file, Target: archive}),
		}})
	}
	if err := env.Execute(ctx, actions); err != nil {
		return nil, err
	}
	return w, nil
}

// Mount shows a product's tree at dest in every later command.
func (w *Workspace) Mount(name, dest string) error {
	path, err := w.env.Tree(w.ctx, name)
	if err != nil {
		return err
	}
	w.root = w.root.With(process.Bind{Source: path, Target: dest})
	return nil
}

// Run runs a tool in dir, a path of the workspace's root.
func (w *Workspace) Run(class, dir, tool string, args ...string) error {
	w.step++
	vars := strings.Fields("HOME=/work PATH=/work/install/bin:/usr/bin LC_ALL=C EMSDK_NODE=" + Node + " EM_NODE_JS=" + Node + " EM_LLVM_ROOT=/work/install/bin EM_BINARYEN_ROOT=/work/install EMCC_CORES=6")
	return w.env.Execute(w.ctx, []task.Action{{Name: fmt.Sprintf("%s.%d.%s", w.Name, w.step, filepath.Base(tool)), Class: class,
		Command: process.Command{Path: tool, Args: args, Dir: dir, Env: vars, Isolated: true, Root: w.root}}})
}
