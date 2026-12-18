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
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/skiasdk"

const linuxTriple = "x86_64-unknown-linux-gnu"

// Bridges are the directories of the modules whose code the bundle is
// selected for, as the catalog resolves them from the declarations.
type Bridges struct {
	// Drawing and Text own the SDK's only Skia translation units.
	Drawing, Text string
	// Trace is another SDK target whose headers those units include. They
	// ship with that target, not the Skia bundle.
	Trace string
}

// The units each owner compiles against Skia. Their includes select the
// headers the bundle carries.
var (
	drawingUnits = []string{"Drawing.cpp", "Graphite.cpp", "SkiaTracing.cpp"}
	textUnits    = []string{"TextRegistry.cpp", "skia_text_backend.cpp"}
)

// units are the bridges' translation units, relative to the checkout.
func (b Bridges) units() []string {
	var paths []string
	for _, unit := range drawingUnits {
		paths = append(paths, filepath.Join(b.Drawing, unit))
	}
	for _, unit := range textUnits {
		paths = append(paths, filepath.Join(b.Text, unit))
	}
	return paths
}

// includes are the other targets' header directories the units include.
func (b Bridges) includes() []string {
	return []string{filepath.Join(b.Trace, "include")}
}

// The Linux bundle's compiler and archiver, in its root.
const (
	clang = "/usr/bin/clang++-21"
	ar    = "/usr/bin/llvm-ar-21"
)

// linuxBundling is what the Linux bundle reads of the system: the
// distribution's Clang and LLVM tools over the native headers the bridges
// include, and the Swift toolchain for its C++ interoperability headers.
var linuxBundling = linuxroot.Environment{Layers: linuxroot.System.Layers, Mounts: linuxroot.Compile.Mounts}

// The bridges' Skia configuration on each role.
var (
	sharedDefines = []string{"-DSK_GRAPHITE", "-DNDEBUG", "-DSK_GAMMA_APPLY_TO_A8", "-DSK_ALLOW_STATIC_GLOBAL_INITIALIZERS=1"}
	linuxDefines  = append([]string{"-DSK_VULKAN"}, sharedDefines...)
	macOSDefines  = append([]string{"-DSK_METAL"}, sharedDefines...)
)

// LinuxBundle builds the Linux SwiftPM artifact bundle from the Linux Skia
// prebuilt that task prebuilt produces.
func LinuxBundle(name, prebuilt string, bridges Bridges) task.Task {
	return linuxBundling.Reads(task.Task{
		Name:    name,
		Role:    role.Linux,
		Needs:   []string{prebuilt},
		Recipe:  recipe,
		Outputs: []string{"zip"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return bridgeInputs(ctx, env, prebuilt, linuxTriple, bridges)
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			skia, sources, err := stagePrebuilt(ctx, env, prebuilt, directory, bridges)
			if err != nil {
				return nil, err
			}
			include, err := swiftInclude(ctx, env)
			if err != nil {
				return nil, err
			}
			// The discovery copies each header from the path the compiler
			// names, so the root holds the Swift headers where the host
			// does. No output records a path.
			root, err := linuxroot.System.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			root.Read(env.Workspace, include).Write(directory)
			command := func(path, dir string, args ...string) *exec.Cmd {
				return process.Command{Path: path, Args: args, Dir: dir, Env: []string{"PATH=/usr/bin", "HOME=" + process.Home}, Isolated: true, Root: root}.Exec()
			}
			headers := filepath.Join(directory, "headers")
			library := filepath.Join(directory, "libNucleusSkia.a")
			zip := filepath.Join(directory, "zip")
			return map[string]string{"zip": zip}, env.Execute(ctx, []task.Action{
				{
					Name: name + ".headers",
					Func: func(ctx context.Context, log io.Writer) error {
						compile := func(_ context.Context, args ...string) *exec.Cmd {
							return command(clang, directory, args...)
						}
						return DiscoverSkiaHeaders(ctx, compile, linuxDefines, filepath.Join(skia, "include", "skia"), include, headers, sources, includes(env, bridges), log)
					},
				},
				{
					Name: name + ".library",
					Func: func(_ context.Context, log io.Writer) error {
						merge := func(staging string) *exec.Cmd { return command(ar, staging, "-M") }
						return MergeLinuxSkia(merge, filepath.Join(skia, "lib"), library, log)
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
	})
}

// MacOSFramework builds the XCFramework the SDK package declares for macOS
// from the macOS Skia prebuilt that task prebuilt produces. Its output is a
// deterministic tar of the framework directory.
func MacOSFramework(name, prebuilt string, bridges Bridges) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Needs:   []string{prebuilt},
		Recipe:  recipe,
		Outputs: []string{"framework"},
		Tools:   []string{"xcode"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return bridgeInputs(ctx, env, prebuilt, "macos-arm64", bridges)
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			skia, sources, err := stagePrebuilt(ctx, env, prebuilt, directory, bridges)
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
			compile := func(ctx context.Context, args ...string) *exec.Cmd {
				return exec.CommandContext(ctx, "xcrun", append([]string{"--sdk", "macosx", "clang++"}, args...)...)
			}
			merge := process.Command{Path: "/usr/bin/libtool", Dir: directory, Env: variables}
			assemble := task.Action{
				Name:  name + ".xcframework",
				After: []string{name + ".headers", name + ".library"},
				Command: process.Command{
					Path: "/usr/bin/xcodebuild",
					Args: []string{"-create-xcframework", "-library", library, "-headers", headers, "-output", framework},
					Dir:  directory,
					Env:  variables,
				},
			}
			if env.Confined {
				// Xcode's compiler and archiver run by path inside the
				// action's root, and Collider writes the framework's layout
				// itself, as it writes the SDK's own frameworks.
				xcode, err := macroot.Selected()
				if err != nil {
					return nil, err
				}
				root, fixed, err := xcode.Action(directory)
				if err != nil {
					return nil, err
				}
				root.Read(env.Workspace)
				fixed = append(fixed, "ZERO_AR_DATE=1")
				clang, err := xcode.Tool("clang++")
				if err != nil {
					return nil, err
				}
				libtool, err := xcode.Tool("libtool")
				if err != nil {
					return nil, err
				}
				compile = func(_ context.Context, args ...string) *exec.Cmd {
					return process.Command{Path: clang, Args: args, Dir: directory, Env: fixed, Isolated: true, Root: root}.Exec()
				}
				merge = process.Command{Path: libtool, Dir: directory, Env: fixed, Isolated: true, Root: root}
				assemble.Command = process.Command{}
				assemble.Func = func(context.Context, io.Writer) error {
					return writeXCFramework(framework, library, headers)
				}
			}
			merge.Args = append([]string{"-static", "-no_warning_for_no_symbols", "-o", library}, archives...)
			err = env.Execute(ctx, []task.Action{
				{
					Name: name + ".headers",
					Func: func(ctx context.Context, log io.Writer) error {
						return DiscoverSkiaHeaders(ctx, compile, macOSDefines, filepath.Join(skia, "include", "skia"), "", headers, sources, includes(env, bridges), log)
					},
				},
				{Name: name + ".library", Command: merge},
				assemble,
			})
			if err != nil {
				return nil, err
			}
			return map[string]string{"framework": output}, archive.Write(filepath.Dir(framework), output)
		},
	}
}

// xcframeworkInfo is the property list of an XCFramework that holds one
// static library for macOS on arm64 with its headers, as Xcode writes it.
const xcframeworkInfo = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AvailableLibraries</key>
	<array>
		<dict>
			<key>BinaryPath</key>
			<string>%[1]s</string>
			<key>HeadersPath</key>
			<string>Headers</string>
			<key>LibraryIdentifier</key>
			<string>macos-arm64</string>
			<key>LibraryPath</key>
			<string>%[1]s</string>
			<key>SupportedArchitectures</key>
			<array>
				<string>arm64</string>
			</array>
			<key>SupportedPlatform</key>
			<string>macos</string>
		</dict>
	</array>
	<key>CFBundlePackageType</key>
	<string>XFWK</string>
	<key>XCFrameworkFormatVersion</key>
	<string>1.0</string>
</dict>
</plist>
`

// writeXCFramework writes the XCFramework at framework that holds the
// static library and its headers for macOS on arm64: the layout and the
// property list Xcode's own tool writes for them.
func writeXCFramework(framework, library, headers string) error {
	slice := filepath.Join(framework, "macos-arm64")
	if err := os.MkdirAll(slice, 0755); err != nil {
		return err
	}
	if err := os.CopyFS(filepath.Join(slice, "Headers"), os.DirFS(headers)); err != nil {
		return err
	}
	data, err := os.ReadFile(library)
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(slice, filepath.Base(library)), data, 0644); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(framework, "Info.plist"), fmt.Appendf(nil, xcframeworkInfo, filepath.Base(library)), 0644)
}

// bridgeInputs keys an SDK artifact by the bridges that select its headers
// and the prebuilt it packages.
func bridgeInputs(ctx context.Context, env *task.Env, prebuilt, platform string, bridges Bridges) (identity.Inputs, error) {
	tree, err := env.Digest(prebuilt, "tree")
	if err != nil {
		return identity.Inputs{}, err
	}
	// Header discovery also reads the private types the drawing units share.
	paths := []string{filepath.Join(bridges.Drawing, "DrawingPriv.hpp")}
	for _, unit := range bridges.units() {
		paths = append(paths, unit, filepath.Join(filepath.Dir(unit), "include"))
	}
	paths = append(paths, bridges.includes()...)
	sources, err := identity.GitSources(ctx, env.Workspace, paths)
	return identity.Inputs{
		Arguments: []string{platform},
		Sources:   sources,
		Consumed:  map[string]string{"prebuilt": tree},
	}, err
}

// stagePrebuilt unpacks the prebuilt and returns it with the bridge paths.
func stagePrebuilt(ctx context.Context, env *task.Env, prebuilt, directory string, bridges Bridges) (string, []string, error) {
	tree, err := env.Fetch(ctx, prebuilt, "tree")
	if err != nil {
		return "", nil, err
	}
	skia := filepath.Join(directory, "prebuilt")
	if err := archive.Extract(tree, skia); err != nil {
		return "", nil, fmt.Errorf("unpack the Skia prebuilt: %w", err)
	}
	var sources []string
	for _, unit := range bridges.units() {
		sources = append(sources, filepath.Join(env.Workspace, unit))
	}
	return skia, sources, nil
}

// includes are the bridges' other header directories in the workspace.
func includes(env *task.Env, bridges Bridges) []string {
	var paths []string
	for _, include := range bridges.includes() {
		paths = append(paths, filepath.Join(env.Workspace, include))
	}
	return paths
}

// swiftInclude leases the Swift toolchain's tree and returns the directory
// of its C++ interoperability headers on this host.
func swiftInclude(ctx context.Context, env *task.Env) (string, error) {
	toolchain, err := env.Environment(ctx, linuxroot.Swift)
	if err != nil {
		return "", err
	}
	include := filepath.Join(toolchain, "usr", "include")
	if _, err := os.Stat(filepath.Join(include, "swift")); err != nil {
		return "", fmt.Errorf("the Swift toolchain lacks its C++ interop headers: %w", err)
	}
	return include, nil
}
