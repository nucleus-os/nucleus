package android

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
	"github.com/nucleus-os/nucleus/collider/internal/skiainclude"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpkg"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const (
	// product is the root package's Android host library, and target the
	// target it builds.
	product = "nucleus-android"
	target  = "NucleusAndroidDeployment"
	// kotlinContract declares the JNI functions the library exports.
	kotlinContract = "core/android/nucleus/src/main/kotlin/dev/nucleus/android/NucleusNative.kt"
	// triple is the Swift SDK target for the oldest API level Nucleus runs on.
	triple = "aarch64-unknown-linux-android" + skia.AndroidAPI
	// minimumThunks is the fewest swift-java AndroidHost thunks a complete
	// JNI extraction exports.
	minimumThunks = 20
)

// Host cross-compiles the Android host library with the Android Swift SDK
// against Skia's Android prebuilt, and requires it to export the Kotlin
// contract's JNI functions and the swift-java thunks and to carry the Swift
// runtime statically. Its tree holds the libraries Gradle packages, with the
// NDK's C++ runtime, and the Java sources swift-java generated.
func Host(name, manifest, prebuilt string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.Linux,
		Needs:   []string{manifest, prebuilt},
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Tools:   []string{"swift", role.AndroidNDKTool},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sdk, err := readSwiftSDK(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := hostSources(ctx, env, manifest)
			if err != nil {
				return identity.Inputs{}, err
			}
			skiaDigest, err := env.Digest(prebuilt, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Arguments: []string{product, triple, sdk.Archive.SHA256},
				Sources:   sources,
				Consumed:  map[string]string{"skia": skiaDigest},
			}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := swiftpkg.CheckLocalPackages(ctx, env.Workspace); err != nil {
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
			swift, err := exec.LookPath("swift")
			if err != nil {
				return nil, err
			}
			toolchain := filepath.Dir(filepath.Dir(swift))
			// swift-build finds the NDK only through ANDROID_NDK_ROOT.
			variables := []string{"HOME=" + os.Getenv("HOME"), "PATH=" + filepath.Dir(swift) + ":/usr/bin:/bin", "ANDROID_NDK_ROOT=" + ndk}
			scratch := filepath.Join(env.Workspace, ".nucleus", "swiftpm", "android-arm64")
			common := []string{
				"--package-path", env.Workspace, "--scratch-path", scratch, "-c", "release",
				"--swift-sdks-path", sdks, "--swift-sdk", triple,
			}
			interop := filepath.Join(sdks, sdk.bundle(), "swift-android", "swift-resources", "usr", "lib", "swift-aarch64", "android")
			build := append(slices.Clone(common), "--disable-automatic-resolution", "--product", product, "--static-swift-stdlib",
				"-Xswiftc", "-disable-cmo")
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
					Command: process.Command{Path: swift, Dir: env.Workspace, Env: variables, Args: append([]string{"package"}, append(slices.Clone(common[:4]), "--only-use-versions-from-resolved-file", "resolve")...)},
				},
				{
					Name: name + ".build", After: []string{name + ".resolve"}, Exclusive: true,
					Command: process.Command{Path: swift, Dir: env.Workspace, Env: variables, Args: append([]string{"build"}, build...), Isolated: true},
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
			return map[string]string{"tree": output}, archive.Write(stage, output)
		},
	}
}

// hostSources are the root manifest and pins, the local packages, the Kotlin
// contract, and the directories of every target the host reaches on Android.
func hostSources(ctx context.Context, env *task.Env, manifest string) ([]identity.Source, error) {
	path, err := env.Fetch(ctx, manifest, "manifest")
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	closure, err := swiftpkg.TargetClosure(bytes.NewReader(data), "android", []string{target})
	if err != nil {
		return nil, err
	}
	paths, err := closure.SourcePaths()
	if err != nil {
		return nil, err
	}
	paths = append(append([]string{"Package.swift", "Package.resolved", kotlinContract}, paths...), swiftpkg.LocalPackages...)
	return identity.GitSources(ctx, env.Workspace, paths)
}
