package sdk

import (
	"context"
	"fmt"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// LayoutPackage stages a single portable source package from the same roots,
// target declarations and file selection used by both SDK slices.
func LayoutPackage(graph framework.Graph) task.Task {
	roots := []string{"AufbauCore", "Aufbau"}
	resolve := func(ctx context.Context, env *task.Env) (SourcePackage, string, error) {
		var shared string
		for _, platform := range []framework.Platform{framework.Linux, framework.MacOS} {
			products := Products(graph, platform)
			for _, root := range roots {
				if !slices.Contains(products, root) || graph.Module(root).Kind != framework.Library {
					return SourcePackage{}, "", fmt.Errorf("%s must ship %s as a Swift library", platform, root)
				}
			}
			if !slices.Equal(graph.Closure(roots, platform), roots) {
				return SourcePackage{}, "", fmt.Errorf("unexpected Aufbau dependencies on %s", platform)
			}
			part, err := section(graph, platform, roots, "")
			if err != nil {
				return SourcePackage{}, "", err
			}
			if shared != "" && part != shared {
				return SourcePackage{}, "", fmt.Errorf("Aufbau has platform-specific declarations")
			}
			shared = part
		}
		manifest := "// swift-tools-version: 6.4\nimport PackageDescription\n" + shared +
			"let package = Package(name: \"Aufbau\", products: sdkProducts, targets: sdkTargets, swiftLanguageModes: [.v6])\n"
		source, err := ResolveSourcePackage(ctx, env.Workspace, graph, framework.Linux, roots, nil)
		return source, manifest, err
	}
	return task.Task{
		Name: "layout.package", Recipe: recipe, Outputs: []string{"package"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			source, manifest, err := resolve(ctx, env)
			return identity.Inputs{Arguments: []string{manifest}, Sources: source.Sources}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			source, manifest, err := resolve(ctx, env)
			if err != nil {
				return nil, err
			}
			path := filepath.Join(dir, "Aufbau")
			if err := source.Stage(path, []byte(manifest)); err != nil {
				return nil, err
			}
			return map[string]string{"package": path + ".tar"}, archive.Write(path, path+".tar")
		},
	}
}
