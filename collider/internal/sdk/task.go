package sdk

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/sdk"

// Producers names the tasks the export reads.
type Producers struct {
	LinuxManifest, MacOSManifest, LinuxSkia string
}

// Export assembles the SDK snapshot on macOS from both roles' declarations,
// the SDK source closure, and both native Skia artifacts.
func Export(name string, producers Producers) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Needs:   []string{producers.LinuxManifest, producers.MacOSManifest, producers.LinuxSkia},
		Recipe:  recipe,
		Outputs: []string{"snapshot"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			source, err := producers.sourcePackage(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			framework, err := skiaXCFramework(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{"macos-xcframework": "sha256:" + framework.SHA256}
			for slot, output := range map[string][2]string{
				"linux-manifest": {producers.LinuxManifest, "manifest"},
				"macos-manifest": {producers.MacOSManifest, "manifest"},
				"linux-skia-zip": {producers.LinuxSkia, "zip"},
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
			framework, err := skiaXCFramework(env.Workspace)
			if err != nil {
				return nil, err
			}
			archive := filepath.Join(directory, sdklayout.SkiaXCFramework+".zip")
			if err := acquire.Download(ctx, framework.URL, framework.SHA256, archive); err != nil {
				return nil, fmt.Errorf("acquire the Skia XCFramework: %w", err)
			}
			unpacked := filepath.Join(directory, "xcframework")
			if output, err := exec.CommandContext(ctx, "ditto", "-x", "-k", archive, unpacked).CombinedOutput(); err != nil {
				return nil, fmt.Errorf("unpack the Skia XCFramework: %w: %s", err, output)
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

type download struct {
	URL    string `json:"url"`
	SHA256 string `json:"sha256"`
}

// skiaXCFramework reads the released XCFramework the export consumes until
// the macOS Skia prebuilt produces it.
func skiaXCFramework(workspace string) (download, error) {
	var prerequisites struct {
		SkiaXCFramework download `json:"skiaXCFramework"`
	}
	data, err := os.ReadFile(filepath.Join(workspace, "collider", "prerequisites.json"))
	if err != nil {
		return download{}, err
	}
	if err := json.Unmarshal(data, &prerequisites); err != nil {
		return download{}, fmt.Errorf("decode collider/prerequisites.json: %w", err)
	}
	if len(prerequisites.SkiaXCFramework.SHA256) != 64 {
		return download{}, fmt.Errorf("collider/prerequisites.json must pin the Skia XCFramework by SHA-256")
	}
	return prerequisites.SkiaXCFramework, nil
}
