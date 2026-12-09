package sdk

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/sdk"

// Producers names the tasks the export reads.
type Producers struct {
	LinuxManifest, MacOSManifest, LinuxSkia, MacOSSkia string
}

// Export assembles the SDK snapshot on macOS from both roles' declarations,
// the SDK source closure, and both native Skia artifacts.
func Export(name string, producers Producers) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Needs:   []string{producers.LinuxManifest, producers.MacOSManifest, producers.LinuxSkia, producers.MacOSSkia},
		Recipe:  recipe,
		Outputs: []string{"snapshot"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			source, err := producers.sourcePackage(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := make(map[string]string)
			for slot, output := range map[string][2]string{
				"linux-manifest": {producers.LinuxManifest, "manifest"},
				"macos-manifest": {producers.MacOSManifest, "manifest"},
				"linux-skia-zip": {producers.LinuxSkia, "zip"},
				"macos-skia":     {producers.MacOSSkia, "framework"},
			} {
				if consumed[slot], err = env.Digest(output[0], output[1]); err != nil {
					return identity.Inputs{}, err
				}
			}
			pins, err := identity.GitSources(ctx, env.Workspace, []string{"Package.resolved"})
			return identity.Inputs{Sources: append(pins, source.Sources...), Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			source, err := producers.sourcePackage(ctx, env)
			if err != nil {
				return nil, err
			}
			sources := filepath.Join(directory, "sources")
			if err := source.Stage(sources); err != nil {
				return nil, err
			}
			framework, err := env.Fetch(ctx, producers.MacOSSkia, "framework")
			if err != nil {
				return nil, err
			}
			unpacked := filepath.Join(directory, "xcframework")
			if err := archive.Extract(framework, unpacked); err != nil {
				return nil, fmt.Errorf("unpack the Skia XCFramework: %w", err)
			}
			zip, err := env.Fetch(ctx, producers.LinuxSkia, "zip")
			if err != nil {
				return nil, err
			}
			snapshot := filepath.Join(directory, "snapshot")
			err = ExportSnapshot(ctx, sources, filepath.Join(unpacked, sdklayout.SkiaXCFramework), zip, snapshot)
			return map[string]string{"snapshot": snapshot}, err
		},
	}
}

func (producers Producers) sourcePackage(ctx context.Context, env *task.Env) (SourcePackage, error) {
	var manifests [2][]byte
	for i, name := range []string{producers.MacOSManifest, producers.LinuxManifest} {
		path, err := env.Fetch(ctx, name, "manifest")
		if err != nil {
			return SourcePackage{}, err
		}
		if manifests[i], err = os.ReadFile(path); err != nil {
			return SourcePackage{}, err
		}
	}
	return ResolveSourcePackage(ctx, env.Workspace, manifests[0], manifests[1])
}
