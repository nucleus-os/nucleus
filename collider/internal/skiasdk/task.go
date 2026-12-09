// Package skiasdk turns a Skia prebuilt into the binary artifacts the Nucleus
// SDK package declares.
package skiasdk

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/skiasdk"

const linuxTriple = "x86_64-unknown-linux-gnu"

// The bridges are the SDK's only Skia translation units. Their includes select
// the headers the bundle carries.
var bridges = []string{
	"core/swift/Sources/NucleusSkiaGraphite/cxx/Graphite.cpp",
	"core/render-cxx/skia/TextRegistry.cpp",
	"core/render-cxx/skia/skia_text_backend.cpp",
}

const (
	clang = "clang++-21"
	ar    = "llvm-ar-21"
)

// LinuxBundle builds the Linux SwiftPM artifact bundle from the Linux Skia
// prebuilt that task prebuilt produces.
func LinuxBundle(name, prebuilt string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.Linux,
		Needs:   []string{prebuilt},
		Recipe:  recipe,
		Outputs: []string{"zip"},
		Tools:   []string{"clang-21", "libfontconfig1-dev", "llvm-21", "swift"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			tree, err := env.Digest(prebuilt, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			var paths []string
			for _, bridge := range bridges {
				paths = append(paths, bridge, filepath.Join(filepath.Dir(bridge), "include"))
			}
			sources, err := identity.GitSources(ctx, env.Workspace, paths)
			return identity.Inputs{
				Arguments: []string{linuxTriple},
				Sources:   sources,
				Consumed:  map[string]string{"prebuilt": tree},
			}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			tree, err := env.Fetch(ctx, prebuilt, "tree")
			if err != nil {
				return nil, err
			}
			skia := filepath.Join(directory, "prebuilt")
			if err := archive.Extract(tree, skia); err != nil {
				return nil, fmt.Errorf("unpack the Skia prebuilt: %w", err)
			}
			include, err := swiftInclude()
			if err != nil {
				return nil, err
			}
			headers := filepath.Join(directory, "headers")
			library := filepath.Join(directory, "libNucleusSkia.a")
			zip := filepath.Join(directory, "zip")
			sources := make([]string, 0, len(bridges))
			for _, bridge := range bridges {
				sources = append(sources, filepath.Join(env.Workspace, bridge))
			}
			return map[string]string{"zip": zip}, env.Execute(ctx, []task.Action{
				{
					Name: name + ".headers",
					Func: func(ctx context.Context, log io.Writer) error {
						return DiscoverSkiaHeaders(ctx, clang, filepath.Join(skia, "include", "skia"), include, headers, sources, log)
					},
				},
				{
					Name: name + ".library",
					Func: func(ctx context.Context, log io.Writer) error {
						return MergeLinuxSkia(ctx, ar, filepath.Join(skia, "lib"), library, log)
					},
				},
				{
					Name:  name + ".zip",
					After: []string{name + ".headers", name + ".library"},
					Func: func(ctx context.Context, log io.Writer) error {
						checksum, err := AssembleLinuxSkia(headers, map[string]string{linuxTriple: library}, zip)
						fmt.Fprintln(log, checksum)
						return err
					},
				},
			})
		},
	}
}

// swiftInclude finds the C++ interoperability headers of the Swift toolchain
// on PATH.
func swiftInclude() (string, error) {
	executable, err := exec.LookPath("swift")
	if err != nil {
		return "", err
	}
	executable, err = filepath.EvalSymlinks(executable)
	if err != nil {
		return "", err
	}
	include := filepath.Join(filepath.Dir(filepath.Dir(executable)), "include")
	if _, err := os.Stat(filepath.Join(include, "swift")); err != nil {
		return "", fmt.Errorf("the Swift toolchain at %s lacks its C++ interop headers: %w", executable, err)
	}
	return include, nil
}
