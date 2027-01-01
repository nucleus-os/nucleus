// Package webtools runs the pinned browser compilers in a fixed offline workspace.
package webtools

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webcompiler"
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
	Dir, Root, Name, Install string
	release                  func()
	env                      *task.Env
	ctx                      context.Context
	root                     *process.Root
	step                     int
}

// Close releases the shared tools and discards this workspace's private cache.
func (w *Workspace) Close() {
	w.release()
	os.RemoveAll(filepath.Join(w.Dir, "em-cache"))
}

// Open mounts the shared installation read-only. Only the cache is writable.
func Open(ctx context.Context, env *task.Env, dir, name string, inputs ...webcompiler.Input) (*Workspace, error) {
	root, err := linuxroot.Web.Root(ctx, env)
	if err != nil {
		return nil, err
	}
	install, err := webcompiler.Install(ctx, env, root, name)
	if err != nil {
		return nil, err
	}
	ready := false
	defer func() {
		if !ready {
			install.Release()
		}
	}()
	root.Binds = append(root.Binds, process.Bind{Source: env.Workspace, Target: "/repo"}, process.Bind{Source: dir, Target: "/work", Writable: true}, process.Bind{Source: install.Path, Target: "/work/install"})
	w := &Workspace{Install: install.Path, release: install.Release, Dir: dir, Root: env.Workspace, Name: name, env: env, ctx: ctx, root: root}
	const cachePath = "/work/install/emscripten/cache"
	actions := []task.Action{{Name: name + ".cache", Class: task.Acquire, Command: process.Command{Path: "/usr/bin/cp", Args: []string{"-a", "--reflink=auto", cachePath, "/work/em-cache"}, Dir: "/work", Isolated: true, Root: root}}}
	for i, input := range inputs {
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
	w.root = root.With(process.Bind{Source: filepath.Join(dir, "em-cache"), Target: cachePath, Writable: true})
	ready = true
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
	return w.env.Execute(w.ctx, []task.Action{{Name: fmt.Sprintf("%s.%d.%s", w.Name, w.step, filepath.Base(tool)), Class: class,
		Command: w.command(dir, tool, args)}})
}

// Step is one of several runs of a tool, which starts once the steps After
// names have ended.
type Step struct {
	Name  string
	After []string
	Args  []string
}

// RunAll runs a tool in dir once for each step, together where their order
// allows. Its actions are named for the steps.
func (w *Workspace) RunAll(class, dir, tool string, steps []Step) error {
	var actions []task.Action
	for _, step := range steps {
		var after []string
		for _, name := range step.After {
			after = append(after, w.Name+"."+name)
		}
		actions = append(actions, task.Action{Name: w.Name + "." + step.Name, After: after, Class: class, Command: w.command(dir, tool, step.Args)})
	}
	return w.env.Execute(w.ctx, actions)
}

func (w *Workspace) command(dir, tool string, args []string) process.Command {
	vars := strings.Fields("HOME=/work PATH=/work/install/bin:/usr/bin LC_ALL=C EMSDK_NODE=" + Node + " EM_NODE_JS=" + Node + " EM_LLVM_ROOT=/work/install/bin EM_BINARYEN_ROOT=/work/install EMCC_CORES=6")
	return process.Command{Path: tool, Args: args, Dir: dir, Env: vars, Isolated: true, Root: w.root}
}
