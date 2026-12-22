// Package androidrelease adds Android to a sealed desktop SDK without
// making Android an input to either desktop platform's qualification.
package androidrelease

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/androidapp"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Candidate retains the desktop package, downloads and documentation.
// Only the descriptor enters Git. The archive is a release asset.
func Candidate(name, desktop string) task.Task {
	const distribution = "android.distribution"
	return task.Task{
		Name: name, Recipe: identity.Module + "/internal/androidrelease",
		Needs: []string{desktop, distribution}, Outputs: []string{"release"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs := identity.Inputs{Consumed: map[string]string{}}
			for _, pair := range [][2]string{{desktop, "release"}, {distribution, "zip"}, {distribution, "descriptor"}} {
				sum, err := env.Digest(pair[0], pair[1])
				if err != nil {
					return inputs, err
				}
				inputs.Consumed[pair[1]] = sum
			}
			return inputs, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			base, err := env.Fetch(ctx, desktop, "release")
			if err != nil {
				return nil, err
			}
			asset, err := env.Fetch(ctx, distribution, "zip")
			if err != nil {
				return nil, err
			}
			descriptor, err := env.Fetch(ctx, distribution, "descriptor")
			if err != nil {
				return nil, err
			}
			return assemble(dir, base, asset, descriptor)
		},
	}
}

func assemble(dir, base, asset, descriptor string) (map[string]string, error) {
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
	const name = androidapp.BundleName + ".zip"
	if record.Repository != sdk.Repository || len(record.Assets) == 0 || slices.ContainsFunc(record.Assets, func(a release.Asset) bool { return a.Name == name }) {
		return nil, fmt.Errorf("expected a desktop SDK release")
	}
	path := filepath.Join(stage, name)
	if err := swiftpmstage.CopyFile(asset, path, 0644); err != nil {
		return nil, err
	}
	meta := filepath.Join(stage, release.PackageDirectory, androidapp.DescriptorName)
	if err := swiftpmstage.CopyFile(descriptor, meta, 0644); err != nil {
		return nil, err
	}
	desc, err := verify(path, meta)
	if err != nil {
		return nil, err
	}
	record.Assets = append(record.Assets, release.Asset{Name: name, Checksum: desc.SHA256})
	// Retain the desktop inventory so publication still catches a missing
	// entry. Enumerating the unpacked package would hide such a loss.
	record.PackageEntries = append(record.PackageEntries, androidapp.DescriptorName)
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

// Verify the two links that cross the package boundary. The standalone
// consumer separately installs and checks every file in this distribution.
func verify(path, meta string) (androidapp.Descriptor, error) {
	var desc androidapp.Descriptor
	data, err := os.ReadFile(meta)
	if err != nil {
		return desc, err
	}
	if err := json.Unmarshal(data, &desc); err != nil {
		return desc, err
	}
	z, err := zip.OpenReader(path)
	if err != nil {
		return desc, err
	}
	defer z.Close()
	f, err := z.Open(androidapp.BundleName + "/android-sdk.json")
	if err != nil {
		return desc, err
	}
	defer f.Close()
	manifest, err := io.ReadAll(f)
	if err != nil {
		return desc, err
	}
	expected, err := androidapp.Describe(path, manifest)
	if err != nil {
		return desc, err
	}
	if !bytes.Equal(data, expected) {
		return desc, fmt.Errorf("Android descriptor does not match release ZIP and manifest")
	}
	return desc, nil
}
