// Package packageinput acquires pinned Swift sources independently of
// the toolchains and configurations that consume the resulting tree.
package packageinput

import (
	"context"
	"fmt"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func Source(name, url, revision string) task.Task {
	return task.Task{
		Name: name, Recipe: identity.Module + "/internal/packageinput", Outputs: []string{"tree"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{url, revision}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			source := filepath.Join(directory, "source")
			if err := acquire.ExportCommit(ctx, url, revision, source); err != nil {
				return nil, fmt.Errorf("acquire %s %s: %w", name, revision, err)
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(source, output)
		},
	}
}
