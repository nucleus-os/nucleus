package android

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
	"github.com/nucleus-os/nucleus/collider/internal/skiainclude"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const (
	// product is the Android host library, and target the module it builds
	// from.
	product = "nucleus-android"
	target  = "NucleusAndroidDeployment"
	// pins are the resolved versions of the packages swift-java depends
	// on, which the generated package resolves offline.
	pins = "core/platform-android/Package.resolved"
	// kotlinContract declares the JNI functions the library exports.
	kotlinContract = "core/android/nucleus/src/main/kotlin/dev/nucleus/android/NucleusNative.kt"
	// triple is the Swift SDK target for the oldest API level Nucleus runs on.
	triple = "aarch64-unknown-linux-android" + skia.AndroidAPI
	// minimumThunks is the fewest swift-java AndroidHost thunks a complete
	// JNI extraction exports.
	minimumThunks = 20
)

// LocalPackages are the submodule checkouts the Android package depends on
// by path, directly or through one another: swift-java and the JNI core it
// names as ../swift-java-jni-core. Resolving the package reads them, so the
// host keys their commits and needs them checked out.
var LocalPackages = []string{"third-party/swift-java", "third-party/swift-java-jni-core"}

// Host cross-compiles the Android host library with the Android Swift SDK
// against Skia's Android prebuilt, and requires it to export the Kotlin
// contract's JNI functions and the swift-java thunks and to carry the Swift
// runtime statically. Its tree holds the libraries Gradle packages, with the
// NDK's C++ runtime, and the Java sources swift-java generated.
//
// SwiftPM builds it, since swift-java's JNI extraction is a SwiftPM plugin:
// Collider stages a package of the modules the library reaches, rendered
// from its declarations.
func Host(graph framework.Graph, name, prebuilt string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.Linux,
		Needs:   []string{prebuilt},
		Recipe:  recipe,
		Outputs: []string{"tree", "imports"},
		Tools:   []string{"swift", role.AndroidNDKTool},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sdk, err := readSwiftSDK(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			_, sources, err := hostSources(ctx, env, graph)
			if err != nil {
				return identity.Inputs{}, err
			}
			skiaDigest, err := env.Digest(prebuilt, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			// The manifest is what the host reads of the declarations: the
			// modules the library reaches on Android, with their settings
			// there. It is rendered against no checkout, so every machine
			// derives the same key.
			manifest, err := hostManifest(graph, "")
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Arguments: []string{product, triple, sdk.Archive.SHA256, manifest},
				Sources:   sources,
				Consumed:  map[string]string{"skia": skiaDigest},
			}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := checkLocalPackages(ctx, env.Workspace); err != nil {
				return nil, err
			}
			pkg, _, err := hostSources(ctx, env, graph)
			if err != nil {
				return nil, err
			}
			ndk, revision, err := env.Baseline.AndroidNDK()
			if err != nil {
				return nil, err
			}
			sdk, err := readSwiftSDK(env.Workspace)
			if err != nil {
				return nil, err
			}
			installed, err := sdk.install(ctx, env, ndk, revision)
			if err != nil {
				return nil, err
			}
			defer installed.Release()
			sdks := installed.Path
			skiaTree, err := env.Tree(ctx, prebuilt)
			if err != nil {
				return nil, err
			}
			linux, err := role.FindLinuxToolchain(ctx)
			if err != nil {
				return nil, err
			}
			swift, toolchain := linux.Swift(), linux.Usr()
			// swift-build finds the NDK only through ANDROID_NDK_ROOT.
			variables := []string{"HOME=" + os.Getenv("HOME"), "PATH=" + filepath.Dir(swift) + ":/usr/bin:/bin", "ANDROID_NDK_ROOT=" + ndk}
			scratch := filepath.Join(env.Workspace, ".nucleus", "swiftpm", "android-arm64")
			// The package stays at one path between runs, so SwiftPM's
			// scratch directory rebuilds only what changed.
			staged := filepath.Join(env.Workspace, ".nucleus", "swiftpm", "android-arm64-package")
			if err := pkg.stage(env.Workspace, staged); err != nil {
				return nil, err
			}
			common := []string{
				"--package-path", staged, "--scratch-path", scratch, "-c", "release",
				"--swift-sdks-path", sdks, "--swift-sdk", triple,
			}
			interop := filepath.Join(sdks, sdk.bundle(), "swift-android", "swift-resources", "usr", "lib", "swift-aarch64", "android")
			build := append(slices.Clone(common), "--disable-automatic-resolution", "--product", product, "--static-swift-stdlib",
				"-Xswiftc", "-disable-cmo",
				// Swift can split inlined C++ paths at the common parent
				// of the NDK and compilation directory before remapping.
				"-Xswiftc", "-file-compilation-dir", "-Xswiftc", "/nucleus",
				"-Xswiftc", "-Xfrontend", "-Xswiftc", "-disable-incremental-llvm-codegen",
				"-Xswiftc", "-Xfrontend", "-Xswiftc", "-no-clang-module-breadcrumbs")
			// Keep source-level debug information without recording where
			// this runner checked out the sources or installed its SDKs.
			for _, mapping := range []string{env.Workspace + "=.", sdks + "=/swift-sdks", ndk + "=/android-ndk", toolchain + "=/swift/usr"} {
				build = append(build, "-Xswiftc", "-debug-prefix-map", "-Xswiftc", mapping,
					"-Xcc", "-ffile-prefix-map="+mapping, "-Xcxx", "-ffile-prefix-map="+mapping)
			}
			build = append(build, skiainclude.Flags(skiaTree)...)
			build = append(build,
				"-Xcc", "-I"+filepath.Join(toolchain, "include"),
				"-Xcxx", "-I"+filepath.Join(toolchain, "include"),
				"-Xlinker", "-L"+filepath.Join(skiaTree, "lib"),
				"-Xlinker", "-L"+interop,
			)
			// Resolution reaches the network; the build stays offline.
			if err := env.Execute(ctx, []task.Action{
				{
					Name:    name + ".resolve",
					Command: process.Command{Path: swift, Dir: staged, Env: variables, Args: append([]string{"package"}, append(slices.Clone(common[:4]), "--only-use-versions-from-resolved-file", "resolve")...)},
				},
				{
					Name: name + ".build", After: []string{name + ".resolve"}, Exclusive: true,
					Command: process.Command{Path: swift, Dir: staged, Env: variables, Args: append([]string{"build"}, build...), Isolated: true},
				},
			}); err != nil {
				return nil, err
			}
			show := exec.CommandContext(ctx, swift, append([]string{"build", "--show-bin-path"}, common...)...)
			show.Env = variables
			binary, err := show.Output()
			if err != nil {
				return nil, fmt.Errorf("locate the Android products: %w", err)
			}
			products := strings.TrimSpace(string(binary))
			imports, err := checkImports(ctx, env, graph, androidBuild{
				scratch: scratch, staged: staged, products: products, directory: directory,
				sdk: filepath.Join(sdks, sdk.bundle(), "swift-android"), variables: variables,
				compiler: filepath.Join(filepath.Dir(swift), "swiftc"),
			})
			if err != nil {
				return nil, err
			}
			contract, err := os.ReadFile(filepath.Join(env.Workspace, kotlinContract))
			if err != nil {
				return nil, err
			}
			library := filepath.Join(products, "lib"+product+".so")
			if err := validate(library, contract); err != nil {
				return nil, err
			}
			generated, err := filepath.Glob(filepath.Join(scratch, "plugins", "outputs", "*", "NucleusAndroidJNI", "destination", "JExtractSwiftPlugin", "src", "generated", "java"))
			if err != nil || len(generated) != 1 {
				return nil, fmt.Errorf("swift-java's generated Java sources: found %d directories", len(generated))
			}
			stage := filepath.Join(directory, "stage")
			abi := filepath.Join(stage, "lib", "arm64-v8a")
			runtime := filepath.Join(ndk, "toolchains", "llvm", "prebuilt", "linux-x86_64", "sysroot", "usr", "lib", "aarch64-linux-android", "libc++_shared.so")
			for from, to := range map[string]string{
				library: filepath.Join(abi, "lib"+product+".so"),
				filepath.Join(products, "libSwiftJava.so"): filepath.Join(abi, "libSwiftJava.so"),
				runtime: filepath.Join(abi, "libc++_shared.so"),
			} {
				if err := copyFile(from, to); err != nil {
					return nil, err
				}
			}
			if err := copyTree(generated[0], filepath.Join(stage, "java")); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output, "imports": imports}, archive.Write(stage, output)
		},
	}
}

// hostPackage is the generated package the host builds.
type hostPackage struct {
	manifest string
	sources  sdk.SourcePackage
}

// hostManifest renders the host's package manifest, with its local
// packages read from workspace.
func hostManifest(graph framework.Graph, workspace string) (string, error) {
	return sdk.RootPackage(graph, framework.Android, []string{target}, product, workspace)
}

// hostSources renders the host's package and returns its key's sources:
// every module the library reaches on Android, the pins, the Kotlin
// contract, and the local packages' commits.
func hostSources(ctx context.Context, env *task.Env, graph framework.Graph) (hostPackage, []identity.Source, error) {
	roots := []string{target}
	manifest, err := hostManifest(graph, env.Workspace)
	if err != nil {
		return hostPackage{}, nil, err
	}
	sources, err := sdk.ResolveSourcePackage(ctx, env.Workspace, graph, framework.Android, roots, nil)
	if err != nil {
		return hostPackage{}, nil, err
	}
	others, err := identity.GitSources(ctx, env.Workspace, append([]string{pins, kotlinContract}, LocalPackages...))
	if err != nil {
		return hostPackage{}, nil, err
	}
	return hostPackage{manifest: manifest, sources: sources}, append(slices.Clone(sources.Sources), others...), nil
}

// stage renders the complete package before updating SwiftPM's inputs.
// The checkout lock protects both the package and its scratch directory.
func (pkg hostPackage) stage(workspace, path string) error {
	next := path + ".incoming"
	if err := os.RemoveAll(next); err != nil {
		return err
	}
	defer os.RemoveAll(next)
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		return err
	}
	if err := pkg.sources.Stage(next, []byte(pkg.manifest)); err != nil {
		return err
	}
	if err := copyFile(filepath.Join(workspace, pins), filepath.Join(next, "Package.resolved")); err != nil {
		return err
	}
	return installPackage(next, path)
}

// Keep an unchanged file and its modification time. Replacing every file
// makes Swift Build recompile the entire destination on a one-file edit.
// Walk only matching directories. Never follow links in a previous stage.
func installPackage(next, path string) error {
	old, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return os.Rename(next, path)
	}
	if err != nil {
		return err
	}
	fresh, err := os.Lstat(next)
	if err != nil {
		return err
	}
	if old.IsDir() && fresh.IsDir() {
		previous, err := os.ReadDir(path)
		if err != nil {
			return err
		}
		entries, err := os.ReadDir(next)
		if err != nil {
			return err
		}
		keep := make(map[string]bool, len(entries))
		for _, entry := range entries {
			name := entry.Name()
			keep[name] = true
			if err := installPackage(filepath.Join(next, name), filepath.Join(path, name)); err != nil {
				return err
			}
		}
		for _, entry := range previous {
			if !keep[entry.Name()] {
				if err := os.RemoveAll(filepath.Join(path, entry.Name())); err != nil {
					return err
				}
			}
		}
		return nil
	}
	if old.Mode().IsRegular() && old.Mode() == fresh.Mode() && old.Size() == fresh.Size() {
		a, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		b, err := os.ReadFile(next)
		if err != nil {
			return err
		}
		if bytes.Equal(a, b) {
			return nil
		}
	}
	if old.IsDir() || fresh.IsDir() {
		if err := os.RemoveAll(path); err != nil {
			return err
		}
	}
	return os.Rename(next, path)
}

// checkLocalPackages requires each local package's submodule to be checked
// out at the commit the superproject records.
func checkLocalPackages(ctx context.Context, workspace string) error {
	command := exec.CommandContext(ctx, "git", append([]string{"-C", workspace, "submodule", "status", "--"}, LocalPackages...)...)
	output, err := command.Output()
	if err != nil {
		return fmt.Errorf("read the Android package's submodules: %w", err)
	}
	var stale []string
	for _, line := range strings.Split(strings.TrimRight(string(output), "\n"), "\n") {
		if line == "" {
			continue
		}
		if fields := strings.Fields(line[1:]); line[0] != ' ' && len(fields) >= 2 {
			stale = append(stale, fields[1])
		}
	}
	if len(stale) > 0 {
		return fmt.Errorf("the Android package's local packages are not checked out at their recorded commits: %s\nrun: git submodule update --init -- %s",
			strings.Join(stale, ", "), strings.Join(LocalPackages, " "))
	}
	return nil
}
