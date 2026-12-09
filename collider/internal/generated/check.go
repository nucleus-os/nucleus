// Package generated checks that committed generated sources match what their
// generators produce from the current inputs.
//
// A generator's "tree" output is a deterministic tar of checkout-relative
// paths. The committed files under the roots it covers must be exactly those
// files, byte for byte.
package generated

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/generated"

// Record is the passing result of a check.
type Record struct {
	Roots     []string `json:"roots"`
	Files     int      `json:"files"`
	Generated string   `json:"generated"`
}

// Check compares producer's tree with the committed files under roots. It
// runs on the producer's role, where the tree already is.
func Check(name, producer, owner string, roots []string) task.Task {
	return task.Task{
		Name:    name,
		Role:    owner,
		Needs:   []string{producer},
		Recipe:  recipe,
		Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			tree, err := env.Digest(producer, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, roots)
			return identity.Inputs{Arguments: roots, Sources: sources, Consumed: map[string]string{"tree": tree}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			tree, err := env.Fetch(ctx, producer, "tree")
			if err != nil {
				return nil, err
			}
			generated := filepath.Join(directory, "generated")
			if err := archive.Extract(tree, generated); err != nil {
				return nil, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, roots)
			if err != nil {
				return nil, err
			}
			committed := make([]string, 0, len(sources))
			for _, source := range sources {
				committed = append(committed, source.Path)
			}
			produced, err := files(generated)
			if err != nil {
				return nil, err
			}
			var stale []string
			for _, path := range produced {
				if !slices.Contains(committed, path) {
					stale = append(stale, path+" (not committed)")
					continue
				}
				want, err := os.ReadFile(filepath.Join(generated, path))
				if err != nil {
					return nil, err
				}
				have, err := os.ReadFile(filepath.Join(env.Workspace, path))
				if err != nil || !bytes.Equal(want, have) {
					stale = append(stale, path)
				}
			}
			for _, path := range committed {
				if !slices.Contains(produced, path) {
					stale = append(stale, path+" (no longer generated)")
				}
			}
			if len(stale) > 0 {
				return nil, fmt.Errorf("committed sources differ from what %s generates:\n  %s\nregenerate them with: collider build %s --output %s:tree=generated.tar && tar -xf generated.tar",
					producer, strings.Join(stale, "\n  "), producer, producer)
			}
			digest, err := env.Digest(producer, "tree")
			if err != nil {
				return nil, err
			}
			record, err := json.Marshal(Record{Roots: roots, Files: len(produced), Generated: digest})
			if err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "record")
			return map[string]string{"record": output}, os.WriteFile(output, record, 0644)
		},
	}
}

func files(root string) ([]string, error) {
	var paths []string
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		relative, err := filepath.Rel(root, path)
		paths = append(paths, filepath.ToSlash(relative))
		return err
	})
	slices.Sort(paths)
	return paths, err
}
