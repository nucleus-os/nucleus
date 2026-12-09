// Package sdkcheck verifies that an exported SDK snapshot carries its package
// manifest and each platform's binary artifact.
package sdkcheck

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/sdkcheck"

// Task checks the snapshot that export produces. Filters select platforms.
func Task(name, export string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Needs:   []string{export},
		Recipe:  recipe,
		Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			platforms, err := selected(env.Filters)
			if err != nil {
				return identity.Inputs{}, err
			}
			snapshot, err := env.Digest(export, "snapshot")
			return identity.Inputs{Arguments: platforms, Consumed: map[string]string{"snapshot": snapshot}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			platforms, err := selected(env.Filters)
			if err != nil {
				return nil, err
			}
			snapshot, err := env.Fetch(ctx, export, "snapshot")
			if err != nil {
				return nil, err
			}
			record, err := CheckSnapshot(snapshot, platforms)
			if err != nil {
				return nil, err
			}
			path := filepath.Join(directory, "record")
			return map[string]string{"record": path}, os.WriteFile(path, record, 0644)
		},
	}
}

func selected(filters []string) ([]string, error) {
	if len(filters) == 0 {
		return CheckPlatforms, nil
	}
	platforms := slices.Compact(slices.Sorted(slices.Values(filters)))
	for _, platform := range platforms {
		if !slices.Contains(CheckPlatforms, platform) {
			return nil, fmt.Errorf("unknown SDK check platform %q (platforms: %v)", platform, CheckPlatforms)
		}
	}
	return platforms, nil
}
