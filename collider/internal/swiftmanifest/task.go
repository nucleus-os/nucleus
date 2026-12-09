package swiftmanifest

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/swiftmanifest"

// Task dumps the root package's declarations on owner with that role's Swift
// toolchain. The manifest selects resources and system libraries by
// platform, so each role's declarations are their own product.
func Task(name, owner string) task.Task {
	return task.Task{
		Name:    name,
		Role:    owner,
		Recipe:  recipe,
		Outputs: []string{"manifest"},
		Tools:   []string{"swift"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{"Package.swift"})
			if err != nil {
				return identity.Inputs{}, err
			}
			if len(sources) != 1 {
				return identity.Inputs{}, fmt.Errorf("no Git-owned Swift manifest at Package.swift")
			}
			return identity.Inputs{Arguments: []string{".", "package", "dump-package"}, Sources: sources}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			path := filepath.Join(directory, "manifest")
			file, err := os.Create(path)
			if err != nil {
				return nil, err
			}
			defer file.Close()
			if err := Dump(ctx, env.Workspace, ".", "swift", file); err != nil {
				return nil, err
			}
			return map[string]string{"manifest": path}, file.Close()
		},
	}
}
