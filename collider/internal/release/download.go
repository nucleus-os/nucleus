package release

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdklayout"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// A Download is a platform whose SDK the Bitmeadow CLI installs, and not
// SwiftPM: one archive, bound to the SDK's commit by a descriptor in the
// package.
type Download struct {
	// Platform names the platform as the release's record does.
	Platform string
	// Recipe is the package whose Verify checks the archive.
	Recipe string
	// Distribution is the task that produces the archive, as its output
	// Output, and the descriptor.
	Distribution, Output string
	// Asset and Descriptor are the names the version carries them under.
	Asset, Descriptor string
	// Verify checks the archive against its descriptor and returns its
	// checksum.
	Verify func(asset, descriptor string) (string, error)
}

// Package assembles the platform's complete SDK package, as Package does for
// one SwiftPM downloads: a release tree of the descriptor and the archive.
// It has no manifest, because no SwiftPM target is the platform's.
func (d Download) Package(name string) task.Task {
	return task.Task{
		Name:    name,
		Needs:   []string{d.Distribution},
		Recipe:  d.Recipe,
		Outputs: []string{"release"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			for _, slot := range []string{d.Output, "descriptor"} {
				digest, err := env.Digest(d.Distribution, slot)
				if err != nil {
					return identity.Inputs{}, err
				}
				consumed[slot] = digest
			}
			return identity.Inputs{Arguments: []string{sdkformat.Repository}, Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			stage := filepath.Join(directory, "stage")
			if err := os.MkdirAll(filepath.Join(stage, sdkformat.PackageDirectory), 0755); err != nil {
				return nil, err
			}
			asset := filepath.Join(stage, d.Asset)
			descriptor := filepath.Join(stage, sdkformat.PackageDirectory, d.Descriptor)
			for slot, destination := range map[string]string{d.Output: asset, "descriptor": descriptor} {
				source, err := env.Fetch(ctx, d.Distribution, slot)
				if err != nil {
					return nil, err
				}
				if err := swiftpmstage.CopyFile(source, destination, 0644); err != nil {
					return nil, err
				}
			}
			checksum, err := d.Verify(asset, descriptor)
			if err != nil {
				return nil, fmt.Errorf("verify the %s SDK: %w", d.Platform, err)
			}
			record := sdkformat.Record{
				Repository: sdkformat.Repository, VersionPlaceholder: sdklayout.VersionPlaceholder,
				Assets: []sdkformat.Asset{{Name: d.Asset, Checksum: checksum, Platform: d.Platform, Descriptor: d.Descriptor}},
			}
			return seal(stage, record, directory)
		},
	}
}
