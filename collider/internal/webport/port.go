// Package webport prepares the Emscripten browser bindings without native Dawn.
package webport

import (
	"context"
	"fmt"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const (
	Name   = "web.emdawn"
	url    = "https://github.com/google/dawn/releases/download/v20261105.214757/emdawnwebgpu_pkg-v20261105.214757.zip"
	digest = "a6295de2d97473924952f8d09888c08165d753d2ec118622c5303e4fc6d7de7b"
	patch  = "platforms/web/patches/device-loss.patch"
)

func Task() task.Task {
	return task.Task{Name: Name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/webport", Outputs: []string{"tree"}, Tools: []string{"patch"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{patch})
			if err == nil && len(sources) != 1 {
				err = fmt.Errorf("missing %s", patch)
			}
			return identity.Inputs{Arguments: []string{digest}, Sources: sources}, err
		},
		Run: build,
	}
}

func build(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	lease, err := acquire.Fetch(ctx, url, digest)
	if err != nil {
		return nil, err
	}
	defer lease.Release()
	port := filepath.Join(dir, "emdawnwebgpu_pkg")
	if err := env.Execute(ctx, []task.Action{
		{Name: Name + ".extract", Class: task.Acquire, Command: process.Command{Path: "/usr/bin/unzip", Args: []string{"-q", lease.Path}, Dir: dir, Isolated: true}},
		{Name: Name + ".patch", After: []string{Name + ".extract"}, Class: task.Generate, Command: process.Command{
			Path: "/usr/bin/patch", Args: []string{"--batch", "--fuzz=0", "-p1", "-i", filepath.Join(env.Workspace, patch)}, Dir: port, Isolated: true}},
	}); err != nil {
		return nil, err
	}
	out := filepath.Join(dir, "port.tar")
	return map[string]string{"tree": out}, archive.Write(port, out)
}
