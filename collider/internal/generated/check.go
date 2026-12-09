// Package generated checks that committed generated sources match what their
// generators produce from the current inputs.
package generated

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/generated"

// Record is the passing result of a check.
type Record struct {
	Committed string `json:"committed"`
	Generated string `json:"generated"`
}

// Check compares a producer's output slot with the committed file. It runs on
// the producer's role, where the output already is.
func Check(name, producer, slot, owner, committed string) task.Task {
	return task.Task{
		Name:    name,
		Role:    owner,
		Needs:   []string{producer},
		Recipe:  recipe,
		Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			output, err := env.Digest(producer, slot)
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{committed})
			if err == nil && len(sources) != 1 {
				err = fmt.Errorf("%s is not a committed file", committed)
			}
			return identity.Inputs{Sources: sources, Consumed: map[string]string{slot: output}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			path, err := env.Fetch(ctx, producer, slot)
			if err != nil {
				return nil, err
			}
			want, err := os.ReadFile(path)
			if err != nil {
				return nil, err
			}
			have, err := os.ReadFile(filepath.Join(env.Workspace, committed))
			if err != nil {
				return nil, err
			}
			if !bytes.Equal(want, have) {
				return nil, fmt.Errorf("%s differs from what %s generates; regenerate it with collider build %s --output %s:%s=%s",
					committed, producer, producer, producer, slot, committed)
			}
			digest, err := env.Digest(producer, slot)
			if err != nil {
				return nil, err
			}
			record, err := json.Marshal(Record{Committed: committed, Generated: digest})
			if err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "record")
			return map[string]string{"record": output}, os.WriteFile(output, record, 0644)
		},
	}
}
