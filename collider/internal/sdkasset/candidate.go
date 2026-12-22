// Package sdkasset attaches a separately verified download to an SDK release.
package sdkasset

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Addition identifies one distribution and checks its descriptor against its download.
type Addition struct {
	Recipe, Distribution, Output string
	Asset, Descriptor            string
	Verify                       func(asset, descriptor string) (string, error)
}

// Candidate retains the base package, its assets and documentation.
func (a Addition) Candidate(name, baseRelease string) task.Task {
	distribution := a.Distribution
	return task.Task{
		Name: name, Recipe: a.Recipe,
		Needs: []string{baseRelease, distribution}, Outputs: []string{"release"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs := identity.Inputs{Consumed: map[string]string{}}
			for _, pair := range [][2]string{{baseRelease, "release"}, {distribution, a.Output}, {distribution, "descriptor"}} {
				sum, err := env.Digest(pair[0], pair[1])
				if err != nil {
					return inputs, err
				}
				inputs.Consumed[pair[1]] = sum
			}
			return inputs, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			base, err := env.Fetch(ctx, baseRelease, "release")
			if err != nil {
				return nil, err
			}
			asset, err := env.Fetch(ctx, distribution, a.Output)
			if err != nil {
				return nil, err
			}
			descriptor, err := env.Fetch(ctx, distribution, "descriptor")
			if err != nil {
				return nil, err
			}
			return a.assemble(dir, base, asset, descriptor)
		},
	}
}

func (a Addition) assemble(dir, base, asset, descriptor string) (map[string]string, error) {
	stage := filepath.Join(dir, "stage")
	if err := archive.Extract(base, stage); err != nil {
		return nil, err
	}
	data, err := os.ReadFile(filepath.Join(stage, release.RecordFile))
	if err != nil {
		return nil, err
	}
	var record release.Record
	if err := json.Unmarshal(data, &record); err != nil {
		return nil, err
	}
	name := a.Asset
	if record.Repository != sdk.Repository || len(record.Assets) == 0 || slices.ContainsFunc(record.Assets, func(a release.Asset) bool { return a.Name == name }) {
		return nil, fmt.Errorf("invalid SDK base or duplicate asset %s", name)
	}
	path := filepath.Join(stage, name)
	if err := swiftpmstage.CopyFile(asset, path, 0644); err != nil {
		return nil, err
	}
	meta := filepath.Join(stage, release.PackageDirectory, a.Descriptor)
	if err := swiftpmstage.CopyFile(descriptor, meta, 0644); err != nil {
		return nil, err
	}
	checksum, err := a.Verify(path, meta)
	if err != nil {
		return nil, err
	}
	record.Assets = append(record.Assets, release.Asset{Name: name, Checksum: checksum})
	// Retain the base inventory so publication still catches a missing
	// entry. Enumerating the unpacked package would hide such a loss.
	record.PackageEntries = append(record.PackageEntries, a.Descriptor)
	slices.Sort(record.PackageEntries)
	data, err = json.MarshalIndent(record, "", "  ")
	if err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(stage, release.RecordFile), append(data, '\n'), 0644); err != nil {
		return nil, err
	}
	out := filepath.Join(dir, "release.tar")
	return map[string]string{"release": out}, archive.Write(stage, out)
}
