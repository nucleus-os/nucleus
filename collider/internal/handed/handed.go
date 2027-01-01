// Package handed lets a finished file stand in for the task that made it, so
// a plan can read a product no store holds without resolving what it was
// made from.
package handed

import (
	"context"
	"fmt"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Product replaces the task made, whose one output is slot, with a task of
// its name that reads nothing: take writes the finished file to a path, and
// its bytes must be the ones digest names.
func Product(made task.Task, slot, digest string, take func(ctx context.Context, path string) error) task.Task {
	return task.Task{
		Name: made.Name, Scope: made.Scope, Recipe: identity.Module + "/internal/handed", Outputs: []string{slot},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{digest}}, nil
		},
		Run: func(ctx context.Context, _ *task.Env, directory string) (map[string]string, error) {
			path := filepath.Join(directory, slot)
			if err := take(ctx, path); err != nil {
				return nil, fmt.Errorf("take %s: %w", made.Name, err)
			}
			sum, err := sdkformat.SHA256File(path)
			if err != nil {
				return nil, err
			}
			if "sha256:"+sum != digest {
				return nil, fmt.Errorf("%s was handed over as sha256:%s, not as %s", made.Name, sum, digest)
			}
			return map[string]string{slot: path}, nil
		},
	}
}
