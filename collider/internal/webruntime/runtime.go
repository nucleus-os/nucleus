// Package webruntime stages only the browser modules that ship beside Wasm.
package webruntime

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const Name = "web.runtime"
const root = "platforms/web/Runtime"

var Files = []string{"application.js", "document.js", "services.js", "graphite.js", "canvas.js",
	"pthread.js", "renderer.js", "worker-frames.js", "worker-surface.js"}

func Task() task.Task {
	return task.Task{Name: Name, Role: role.Linux, Target: "browser", Configuration: "release",
		Recipe: identity.Module + "/internal/webruntime", Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			var paths []string
			for _, name := range Files {
				paths = append(paths, filepath.Join(root, name))
			}
			sources, err := identity.GitSources(ctx, env.Workspace, paths)
			if err == nil && len(sources) != len(paths) {
				err = fmt.Errorf("incomplete browser runtime at %s", root)
			}
			return identity.Inputs{Sources: sources}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			stage := filepath.Join(dir, "runtime")
			if err := os.Mkdir(stage, 0755); err != nil {
				return nil, err
			}
			for _, name := range Files {
				data, err := os.ReadFile(filepath.Join(env.Workspace, root, name))
				if err != nil {
					return nil, err
				}
				if err := os.WriteFile(filepath.Join(stage, name), data, 0644); err != nil {
					return nil, err
				}
			}
			out := filepath.Join(dir, "runtime.tar")
			return map[string]string{"tree": out}, archive.Write(stage, out)
		},
	}
}
