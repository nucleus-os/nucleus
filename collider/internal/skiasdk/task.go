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
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/skiasdk"

const linuxTriple = "x86_64-unknown-linux-gnu"

// The bridges are the SDK's only Skia translation units. Their includes select
// the headers the bundle carries.
var bridges = []string{
	"core/swift/Sources/NucleusSkiaGraphite/cxx/Drawing.cpp",
	"core/swift/Sources/NucleusSkiaGraphite/cxx/Graphite.cpp",
	"core/swift/Sources/NucleusSkiaGraphite/cxx/SkiaTracing.cpp",
	"core/render-cxx/skia/TextRegistry.cpp",
	"core/render-cxx/skia/skia_text_backend.cpp",
}

// bridgeIncludes are the other SDK targets' header directories the bridges
// include. Their headers ship with those targets, not the Skia bundle.
var bridgeIncludes = []string{
	"bindings/tracy/Sources/TracyBridge/include",
}

const (
	clang = "clang++-21"
	ar    = "llvm-ar-21"
)

// The bridges' Skia configuration on each role.
var (
	sharedDefines = []string{"-DSK_GRAPHITE", "-DNDEBUG", "-DSK_GAMMA_APPLY_TO_A8", "-DSK_ALLOW_STATIC_GLOBAL_INITIALIZERS=1"}
	linuxDefines  = append([]string{"-DSK_VULKAN"}, sharedDefines...)
	macOSDefines  = append([]string{"-DSK_METAL"}, sharedDefines...)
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
			return bridgeInputs(ctx, env, prebuilt, linuxTriple)
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			skia, sources, err := stagePrebuilt(ctx, env, prebuilt, directory)
			if err != nil {
				return nil, err
			}
			include, err := swiftInclude(ctx)
			if err != nil {
				return nil, err
			}
			headers := filepath.Join(directory, "headers")
			library := filepath.Join(directory, "libNucleusSkia.a")
			zip := filepath.Join(directory, "zip")
			return map[string]string{"zip": zip}, env.Execute(ctx, []task.Action{
				{
					Name: name + ".headers",
					Func: func(ctx context.Context, log io.Writer) error {
						compile := func(ctx context.Context, args ...string) *exec.Cmd {
							return process.Isolated(ctx, clang, args...)
						}
						return DiscoverSkiaHeaders(ctx, compile, linuxDefines, filepath.Join(skia, "include", "skia"), include, headers, sources, includes(env), log)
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

// MacOSFramework builds the XCFramework the SDK package declares for macOS
// from the macOS Skia prebuilt that task prebuilt produces. Its output is a
// deterministic tar of the framework directory.
func MacOSFramework(name, prebuilt string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Needs:   []string{prebuilt},
		Recipe:  recipe,
		Outputs: []string{"framework"},
		Tools:   []string{"xcode"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return bridgeInputs(ctx, env, prebuilt, "macos-arm64")
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			skia, sources, err := stagePrebuilt(ctx, env, prebuilt, directory)
			if err != nil {
				return nil, err
			}
			headers := filepath.Join(directory, "headers")
			library := filepath.Join(directory, "libNucleusSkia.a")
			framework := filepath.Join(directory, "stage", sdklayout.SkiaXCFramework)
			output := filepath.Join(directory, "framework")
			archives, err := filepath.Glob(filepath.Join(skia, "lib", "*.a"))
			if err != nil || len(archives) == 0 {
				return nil, fmt.Errorf("the Skia prebuilt has no static archives")
			}
			// Apple's archivers stamp member times unless ZERO_AR_DATE is set.
			variables := append(os.Environ(), "ZERO_AR_DATE=1")
			err = env.Execute(ctx, []task.Action{
				{
					Name: name + ".headers",
					Func: func(ctx context.Context, log io.Writer) error {
						compile := func(ctx context.Context, args ...string) *exec.Cmd {
							return exec.CommandContext(ctx, "xcrun", append([]string{"--sdk", "macosx", "clang++"}, args...)...)
						}
						return DiscoverSkiaHeaders(ctx, compile, macOSDefines, filepath.Join(skia, "include", "skia"), "", headers, sources, includes(env), log)
					},
				},
				{
					Name:    name + ".library",
					Command: process.Command{Path: "/usr/bin/libtool", Args: append([]string{"-static", "-no_warning_for_no_symbols", "-o", library}, archives...), Dir: directory, Env: variables},
				},
				{
					Name:  name + ".xcframework",
					After: []string{name + ".headers", name + ".library"},
					Command: process.Command{
						Path: "/usr/bin/xcodebuild",
						Args: []string{"-create-xcframework", "-library", library, "-headers", headers, "-output", framework},
						Dir:  directory,
						Env:  variables,
					},
				},
			})
			if err != nil {
				return nil, err
			}
			return map[string]string{"framework": output}, archive.Write(filepath.Dir(framework), output)
		},
	}
}

// bridgeInputs keys an SDK artifact by the bridges that select its headers
// and the prebuilt it packages.
func bridgeInputs(ctx context.Context, env *task.Env, prebuilt, platform string) (identity.Inputs, error) {
	tree, err := env.Digest(prebuilt, "tree")
	if err != nil {
		return identity.Inputs{}, err
	}
	// Header discovery also reads the private types shared by both units.
	paths := []string{"core/swift/Sources/NucleusSkiaGraphite/cxx/DrawingPriv.hpp"}
	for _, bridge := range bridges {
		paths = append(paths, bridge, filepath.Join(filepath.Dir(bridge), "include"))
	}
	paths = append(paths, bridgeIncludes...)
	sources, err := identity.GitSources(ctx, env.Workspace, paths)
	return identity.Inputs{
		Arguments: []string{platform},
		Sources:   sources,
		Consumed:  map[string]string{"prebuilt": tree},
	}, err
}

// stagePrebuilt unpacks the prebuilt and returns it with the bridge paths.
func stagePrebuilt(ctx context.Context, env *task.Env, prebuilt, directory string) (string, []string, error) {
	tree, err := env.Fetch(ctx, prebuilt, "tree")
	if err != nil {
		return "", nil, err
	}
	skia := filepath.Join(directory, "prebuilt")
	if err := archive.Extract(tree, skia); err != nil {
		return "", nil, fmt.Errorf("unpack the Skia prebuilt: %w", err)
	}
	sources := make([]string, 0, len(bridges))
	for _, bridge := range bridges {
		sources = append(sources, filepath.Join(env.Workspace, bridge))
	}
	return skia, sources, nil
}

// includes are bridgeIncludes in the workspace.
func includes(env *task.Env) []string {
	paths := make([]string, 0, len(bridgeIncludes))
	for _, include := range bridgeIncludes {
		paths = append(paths, filepath.Join(env.Workspace, include))
	}
	return paths
}

// swiftInclude finds the C++ interoperability headers of the Linux Swift
// toolchain.
func swiftInclude(ctx context.Context) (string, error) {
	toolchain, err := role.FindLinuxToolchain(ctx)
	if err != nil {
		return "", err
	}
	include := filepath.Join(toolchain.Usr(), "include")
	if _, err := os.Stat(filepath.Join(include, "swift")); err != nil {
		return "", fmt.Errorf("the Swift toolchain at %s lacks its C++ interop headers: %w", toolchain.Bin, err)
	}
	return include, nil
}
