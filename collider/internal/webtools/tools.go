// Package webtools runs the pinned browser compilers in a fixed offline workspace.
package webtools

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
)

func Versions(ctx context.Context) ([]string, error) {
	node, err := exec.LookPath("node")
	if err != nil {
		return nil, err
	}
	f, err := os.Open(node)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	hash := sha256.New()
	if _, err = io.Copy(hash, f); err != nil {
		return nil, err
	}
	versions, err := exec.CommandContext(ctx, "/usr/bin/dpkg-query", "-W", "python3").Output()
	return []string{websdk.Emscripten.SHA256, fmt.Sprintf("node=%x", hash.Sum(nil)), string(versions)}, err
}

type Workspace struct {
	Dir, Root, Name string
	env             *task.Env
	ctx             context.Context
	mounts          []string
	step            int
}

func Open(ctx context.Context, env *task.Env, dir, name string, inputs ...websdk.Input) (*Workspace, error) {
	node, err := exec.LookPath("node")
	if err != nil {
		return nil, err
	}
	w := &Workspace{Dir: dir, Root: env.Workspace, Name: name, env: env, ctx: ctx}
	w.mounts = []string{"--unshare-all", "--die-with-parent", "--ro-bind", "/usr", "/usr", "--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64", "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--ro-bind", node, "/tools/node", "--ro-bind", env.Workspace, "/repo", "--bind", dir, "/work"}
	var actions []task.Action
	for i, input := range append([]websdk.Input{websdk.Emscripten}, inputs...) {
		file, release, err := input.Open(ctx, env.Workspace)
		if err != nil {
			return nil, err
		}
		defer release()
		actions = append(actions, task.Action{Name: fmt.Sprintf("%s.tool%d", name, i), Class: task.Acquire, Command: process.Command{Path: "/usr/bin/tar", Args: []string{"-xf", file}, Dir: dir, Isolated: true}})
	}
	if err := env.Execute(ctx, actions); err != nil {
		return nil, err
	}
	return w, nil
}

func (w *Workspace) Mount(name, dest string) error {
	path, err := w.env.Tree(w.ctx, name)
	if err != nil {
		return err
	}
	w.mounts = append(w.mounts, "--ro-bind", path, dest)
	return nil
}

func (w *Workspace) Run(class, dir, tool string, args ...string) error {
	w.step++
	cmd := append([]string{}, w.mounts...)
	cmd = append(cmd, "--chdir", dir, tool)
	cmd = append(cmd, args...)
	vars := strings.Fields("HOME=/work PATH=/work/install/bin:/tools:/usr/bin:/bin LC_ALL=C EMSDK_NODE=/tools/node EM_NODE_JS=/tools/node EM_LLVM_ROOT=/work/install/bin EM_BINARYEN_ROOT=/work/install EMCC_CORES=6")
	return w.env.Execute(w.ctx, []task.Action{{Name: fmt.Sprintf("%s.%d.%s", w.Name, w.step, filepath.Base(tool)), Class: class, Command: process.Command{Path: "/usr/bin/bwrap", Args: cmd, Env: vars}}})
}
