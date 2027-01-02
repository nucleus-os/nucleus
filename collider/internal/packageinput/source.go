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

const recipe = identity.Module + "/internal/packageinput"

// Source is the tree of revision of the package at url, holding each of
// submodules, its own submodules by path, at the commit it pins.
func Source(name, url, revision string, submodules ...string) task.Task {
	return task.Task{
		Name: name, Recipe: recipe, Outputs: []string{"tree"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: append([]string{url, revision}, submodules...)}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			return export(ctx, name, directory, url, revision, submodules)
		},
	}
}

// Pinned is the tree of the commit the checkout records for the submodule
// at gitlink, fetched from url. It keys on the gitlink alone, so a hit needs
// no checkout of the submodule.
func Pinned(name, gitlink, url string, submodules ...string) task.Task {
	pinned := func(ctx context.Context, env *task.Env) ([]identity.Source, string, error) {
		sources, err := identity.GitSources(ctx, env.Workspace, []string{gitlink})
		if err != nil {
			return nil, "", err
		}
		for _, source := range sources {
			if source.Path == gitlink && source.Mode == "160000" {
				return sources, source.Object, nil
			}
		}
		return nil, "", fmt.Errorf("%s is not a pinned gitlink", gitlink)
	}
	return task.Task{
		Name: name, Recipe: recipe, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, _, err := pinned(ctx, env)
			return identity.Inputs{Arguments: append([]string{url}, submodules...), Sources: sources}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			_, revision, err := pinned(ctx, env)
			if err != nil {
				return nil, err
			}
			return export(ctx, name, directory, url, revision, submodules)
		},
	}
}

func export(ctx context.Context, name, directory, url, revision string, submodules []string) (map[string]string, error) {
	source := filepath.Join(directory, "source")
	if err := acquire.ExportCommit(ctx, url, revision, source, submodules...); err != nil {
		return nil, fmt.Errorf("acquire %s %s: %w", name, revision, err)
	}
	output := filepath.Join(directory, "tree.tar")
	return map[string]string{"tree": output}, archive.Write(source, output)
}
