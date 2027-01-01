// Package android assembles the Android host and its Gradle project.
package android

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidjni"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidlink"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skiainclude"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const (
	// product is the Android host library, and target the module it builds
	// from.
	product = "bitmeadow-android"
	target  = "AndroidDeployment"
	// kotlinContract declares the JNI functions the library exports.
	kotlinContract = "platforms/android/gradle/bitmeadow/src/main/kotlin/cloud/bitmeadow/android/BitmeadowNative.kt"
	// triple is the Swift SDK target for the oldest API level Bitmeadow runs on.
	triple = androidjni.Triple
	recipe = identity.Module + "/internal/android"
	// minimumThunks is the fewest swift-java AndroidHost thunks a complete
	// JNI extraction exports.
	minimumThunks = 20
)

// Host cross-compiles the Android host library with the Android Swift SDK
// against Skia's Android prebuilt, and requires it to export the Kotlin
// contract's JNI functions and the swift-java thunks and to share one Swift
// runtime with SwiftJava. Its tree holds the libraries Gradle packages, with the
// NDK's C++ runtime, and the Java sources swift-java generated.
//
// SwiftPM builds only the destination source graph. The separately
// keyed bindings supply generated Swift, Java and the Android runtime.
func Host(graph framework.Graph, name, prebuilt, bindings string) task.Task {
	return packageTask(graph, name, prebuilt, bindings, []string{target}, product, "android-host", false)
}

// SDK builds the Android archive independently of the qualification applications.
// sdkProducts are the libraries an application may import.
var sdkProducts = []string{"Bitmeadow", "BitmeadowGPU", "BitmeadowGPUView"}

func SDK(graph framework.Graph, name, prebuilt, bindings string) task.Task {
	return packageTask(graph, name, prebuilt, bindings, append(slices.Clone(sdkProducts), androidjni.Module), "bitmeadow-sdk", "android-sdk", true)
}

func packageTask(graph framework.Graph, name, prebuilt, bindings string, roots []string, product, work string, static bool) task.Task {
	return androidjni.Environment.Reads(task.Task{
		Name:    name,
		Role:    role.Linux,
		Needs:   []string{prebuilt, bindings},
		Recipe:  recipe,
		Outputs: []string{"tree", "imports"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sdk, err := androidjni.ReadSwiftSDK(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			pkg, sources, err := hostSources(ctx, env, graph, roots, product, static)
			if err != nil {
				return identity.Inputs{}, err
			}
			skiaDigest, err := env.Digest(prebuilt, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			bindingDigest, err := env.Digest(bindings, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Arguments: []string{product, triple, sdk.Archive.SHA256, pkg.manifest, strings.Join(pkg.entries, ",")},
				Sources:   sources,
				Consumed:  map[string]string{"skia": skiaDigest, "bindings": bindingDigest},
			}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			bindingTree, err := env.Tree(ctx, bindings)
			if err != nil {
				return nil, err
			}
			pkg, _, err := hostSources(ctx, env, graph, roots, product, static)
			if err != nil {
				return nil, err
			}
			skiaTree, err := env.Tree(ctx, prebuilt)
			if err != nil {
				return nil, err
			}
			scratch := filepath.Join(env.Workspace, ".bitmeadow", "swiftpm", work)
			// The package stays at one path between runs, so SwiftPM's
			// scratch directory rebuilds only what changed.
			staged := filepath.Join(env.Workspace, ".bitmeadow", "swiftpm", work+"-package")
			if err := pkg.stage(bindingTree, staged); err != nil {
				return nil, err
			}
			if err := swiftpmstage.OpenScratch(scratch); err != nil {
				return nil, err
			}
			// The commands write the package's build and the task's own
			// directory, and read the rest of the checkout.
			chain, err := androidjni.OpenToolchain(ctx, env, scratch, staged, directory)
			if err != nil {
				return nil, err
			}
			defer chain.Installed.Release()
			swift := chain.Swift
			common := []string{
				"--package-path", staged, "--scratch-path", scratch, "-c", "release",
				"--swift-sdks-path", androidjni.SDKs, "--swift-sdk", triple,
			}
			interop := filepath.Join(chain.SDKRoot, "swift-resources", "usr", "lib", "swift-aarch64", "android")
			build := append(slices.Clone(common), "--disable-automatic-resolution", "--product", product)
			linkMap := filepath.Join(scratch, "bitmeadow.map")
			if !static {
				build = append(build, "-Xlinker", "-Map="+linkMap)
			}
			build = append(build, chain.Flags...)
			build = append(build, skiainclude.Flags(skiaTree)...)
			build = append(build,
				"-Xcc", "-I"+filepath.Join(chain.Usr, "include"),
				"-Xcxx", "-I"+filepath.Join(chain.Usr, "include"),
				"-Xlinker", "-L"+filepath.Join(skiaTree, "lib"),
				"-Xlinker", "-L"+interop,
			)
			build = append(build, "-Xswiftc", "-I"+filepath.Join(bindingTree, "modules"), "-Xswiftc", "-I"+filepath.Join(bindingTree, "modules", "CSwiftJavaJNI"), "-Xlinker", "-L"+bindingTree)
			if err := env.Execute(ctx, []task.Action{
				{
					Name: name + ".build", Exclusive: true,
					Command: chain.Command(swift, staged, append([]string{"build"}, build...)...),
				},
			}); err != nil {
				return nil, err
			}
			binary, err := chain.Command(swift, staged, append([]string{"build", "--show-bin-path"}, common...)...).Exec().Output()
			if err != nil {
				return nil, fmt.Errorf("locate the Android products: %w", err)
			}
			products := strings.TrimSpace(string(binary))
			built := androidBuild{
				roots: roots, product: product,
				scratch: scratch, staged: staged, products: products, directory: directory, bindings: bindingTree,
				sdk: chain.SDKRoot, command: chain.Command,
				compiler: filepath.Join(filepath.Dir(swift), "swiftc"),
			}
			imports, err := checkImports(ctx, env, graph, built)
			if err != nil {
				return nil, err
			}
			if static {
				return stageSDK(ctx, env, graph, built, skiaTree, imports, chain.NDK)
			}
			contract, err := os.ReadFile(filepath.Join(env.Workspace, kotlinContract))
			if err != nil {
				return nil, err
			}
			library := filepath.Join(products, "lib"+product+".so")
			if err := androidlink.CheckLinkMap(linkMap); err != nil {
				return nil, err
			}
			if err := validate(library, contract, bindingTree); err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "stage")
			if err := androidapp.StageRuntime(stage, library, bindingTree, chain.SwiftUSR(), chain.NDKTree, licenses(env.Workspace)); err != nil {
				return nil, err
			}
			if err := swiftpmstage.CopyTree(filepath.Join(bindingTree, "java"), filepath.Join(stage, "java")); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output, "imports": imports}, archive.Write(stage, output)
		},
	})
}

// hostPackage is the generated package the host builds.
type hostPackage struct {
	application bool
	manifest    string
	entries     []string
	sources     sdk.SourcePackage
}

// hostSources keys the generated manifest, destination sources and Kotlin contract.
func hostSources(ctx context.Context, env *task.Env, graph framework.Graph, roots []string, product string, static bool) (hostPackage, []identity.Source, error) {
	manifest, err := sdk.RootPackage(graph, framework.Android, roots, product, static)
	if err != nil {
		return hostPackage{}, nil, err
	}
	sources, err := sdk.ResolveSourcePackage(ctx, env.Workspace, graph, framework.Android, roots, nil)
	if err != nil {
		return hostPackage{}, nil, err
	}
	sources.Sources = slices.DeleteFunc(sources.Sources, func(file identity.Source) bool {
		for _, module := range []string{"AndroidCore", androidjni.Module} {
			if strings.HasPrefix(file.Path, graph.Module(module).Path+"/") {
				return !androidjni.Included(file.Path, static)
			}
		}
		return false
	})
	if static {
		return hostPackage{application: true, manifest: manifest, sources: sources}, sources.Sources, nil
	}
	others, err := identity.GitSources(ctx, env.Workspace, []string{kotlinContract, "LICENSE", "third-party/swift-java", "third-party/swift-java-jni-core"})
	if err != nil {
		return hostPackage{}, nil, err
	}
	var entries []string
	for _, name := range graph.Closure(roots, framework.Android) {
		if entry := graph.Module(name).AndroidEntry; entry != "" {
			entries = append(entries, name+"="+entry)
		}
	}
	return hostPackage{manifest: manifest, sources: sources, entries: entries}, append(slices.Clone(sources.Sources), others...), nil
}

// stage renders the complete package before updating SwiftPM's inputs.
// The checkout lock protects both the package and its scratch directory.
func (pkg hostPackage) stage(bindings, path string) error {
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
	for _, entry := range pkg.entries {
		name, app, _ := strings.Cut(entry, "=")
		source := fmt.Sprintf("import Bitmeadow\n@MainActor package func registeredApplication() { %s.main() }\n", app)
		if err := os.WriteFile(filepath.Join(next, "Sources", name, "Registration.swift"), []byte(source), 0644); err != nil {
			return err
		}
	}
	if pkg.application {
		bindings = filepath.Join(bindings, "application")
	}
	if err := swiftpmstage.CopyTree(filepath.Join(bindings, "swift"), filepath.Join(next, "Sources", androidjni.Module, "Generated")); err != nil {
		return err
	}
	return swiftpmstage.Install(next, path)
}
