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
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const recipe = identity.Module + "/internal/generated"

// Record is the passing result of a check.
type Record struct {
	Roots     []string `json:"roots"`
	Files     int      `json:"files"`
	Generated string   `json:"generated"`
}

// Generator is a task whose "tree" output is committed under Roots, which
// hold nothing else.
type Generator struct {
	// Name is what `collider generate` takes, and prefixes the check's name.
	Name     string
	Producer string
	// Role is the producer's role, where its tree already is.
	Role  string
	Roots []string
}

// Check compares the producer's tree with the committed files under the
// roots.
func (g Generator) Check() task.Task {
	name, producer, roots := g.Name+".generated-check", g.Producer, g.Roots
	return task.Task{
		Name:    name,
		Role:    g.Role,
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
				return nil, fmt.Errorf("committed sources differ from what %s generates:\n  %s\nregenerate them with: collider generate %s",
					producer, strings.Join(stale, "\n  "), g.Name)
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

// Write makes the committed files under the roots exactly tree's: it writes
// every generated file and removes each tracked file under the roots that
// is no longer generated. Untracked files are left alone.
func (g Generator) Write(ctx context.Context, workspace, tree string) error {
	scratch, err := os.MkdirTemp("", "collider-generate-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(scratch)
	generated := filepath.Join(scratch, "tree")
	if err := archive.Extract(tree, generated); err != nil {
		return err
	}
	produced, err := files(generated)
	if err != nil {
		return err
	}
	for _, path := range produced {
		if !g.covers(path) {
			return fmt.Errorf("%s generates %s, outside its roots %s", g.Producer, path, strings.Join(g.Roots, ", "))
		}
	}
	list := exec.CommandContext(ctx, "git", append([]string{"ls-files", "-z", "--"}, g.Roots...)...)
	list.Dir = workspace
	listed, err := list.Output()
	if err != nil {
		return fmt.Errorf("list the tracked files under %s: %w", strings.Join(g.Roots, ", "), err)
	}
	for _, path := range strings.Split(strings.TrimSuffix(string(listed), "\x00"), "\x00") {
		if path != "" && !slices.Contains(produced, path) {
			if err := os.Remove(filepath.Join(workspace, path)); err != nil && !os.IsNotExist(err) {
				return err
			}
		}
	}
	for _, path := range produced {
		data, err := os.ReadFile(filepath.Join(generated, path))
		if err != nil {
			return err
		}
		target := filepath.Join(workspace, path)
		if err := os.MkdirAll(filepath.Dir(target), 0755); err != nil {
			return err
		}
		if err := os.WriteFile(target, data, 0644); err != nil {
			return err
		}
	}
	return nil
}

func (g Generator) covers(path string) bool {
	for _, root := range g.Roots {
		if path == root || strings.HasPrefix(path, root+"/") {
			return true
		}
	}
	return false
}
