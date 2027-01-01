package androidjni

import (
	"context"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidlink"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/javapackage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// The runtime's shared library, beside the modules directory of its tree.
const library = "libSwiftJava.so"

// Runtime compiles the pinned SwiftJava packages for Android. It reads none
// of the application's sources, so an edit to those never repeats it.
func Runtime(name, generator string) task.Task {
	return Environment.Reads(task.Task{
		Name: name, Needs: []string{generator}, Role: role.Linux, Recipe: recipe,
		Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sdk, err := ReadSwiftSDK(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			tools, err := env.Digest(generator, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, javapackage.LocalPackages)
			return identity.Inputs{Consumed: map[string]string{"generator": tools}, Sources: sources, Arguments: []string{Triple, sdk.Archive.SHA256}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := javapackage.CheckLocalPackages(ctx, env.Workspace); err != nil {
				return nil, err
			}
			chain, err := OpenToolchain(ctx, env, directory)
			if err != nil {
				return nil, err
			}
			defer chain.Installed.Release()
			products, err := env.Tree(ctx, generator)
			if err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "stage")
			if err := swiftpmstage.CopyTree(filepath.Join(env.Workspace, jniCore, "Sources", "CSwiftJavaJNI", "include"), filepath.Join(stage, "modules", "CSwiftJavaJNI")); err != nil {
				return nil, err
			}
			if err := chain.buildRuntime(ctx, env, name, directory, stage, filepath.Join(products, "SwiftJavaMacros")); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(stage, output)
		},
	})
}

// Compile the destination side of the pinned SwiftJava product. Reuse the
// macro built for jextract instead of asking a second SwiftPM destination
// to rebuild the entire Linux SwiftSyntax graph. Swift Build also appends
// -serialize-debugging-options, which puts checkout paths in binary modules.
func (c toolchain) buildRuntime(ctx context.Context, env *task.Env, name, directory, stage, macro string) error {
	// The driver also emits documentation and module-wrapping objects.
	// Publish only the binary modules the host compiler loads.
	modules := filepath.Join(directory, "modules")
	if err := os.MkdirAll(modules, 0755); err != nil {
		return err
	}
	swiftc := filepath.Join(c.Usr, "bin", "swiftc")
	swiftResources := filepath.Join(c.SDKRoot, "swift-resources", "usr", "lib", "swift-aarch64")
	targetFlags := []string{"-target", Triple, "-sdk", filepath.Join(c.SDKRoot, "ndk-sysroot"),
		"-resource-dir", swiftResources}
	compile := append(slices.Clone(targetFlags), "-O", "-g", "-wmo", "-parse-as-library", "-DSWIFT_PACKAGE", "-disable-cmo",
		"-Xfrontend", "-disable-incremental-llvm-codegen", "-Xfrontend", "-no-clang-module-breadcrumbs",
		"-Xfrontend", "-no-serialize-debugging-options", "-avoid-emit-module-source-info",
		"-file-compilation-dir", "/bitmeadow", "-I", modules, "-I", filepath.Join(stage, "modules", "CSwiftJavaJNI"),
		"-debug-prefix-map", env.Workspace+"=.")
	var actions []task.Action
	var objects, after []string
	names := []string{"SwiftJavaJNICore", "SwiftJava", "SwiftJavaRuntimeSupport"}
	for _, module := range names {
		pkg := swiftJava
		args := append(slices.Clone(compile), "-module-name", module)
		if module == "SwiftJavaJNICore" {
			pkg = jniCore
			args = append(args, "-swift-version", "6", "-package-name", "swift_java_jni_core")
		} else {
			args = append(args, "-swift-version", "5", "-package-name", "swift_java", "-load-plugin-executable", macro+"#SwiftJavaMacros")
			if module == "SwiftJava" {
				args = append(args, "-enable-upcoming-feature", "ImplicitOpenExistentials")
			}
		}
		object := filepath.Join(directory, module+".o")
		objects = append(objects, object)
		args = append(args, "-emit-module-path", filepath.Join(modules, module+".swiftmodule"), "-c", "-o", object)
		root := filepath.Join(env.Workspace, pkg, "Sources", module)
		if err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if entry.Type().IsRegular() && strings.HasSuffix(path, ".swift") {
				file, err := filepath.Rel(env.Workspace, path)
				if err != nil {
					return err
				}
				args = append(args, file)
			}
			return nil
		}); err != nil {
			return err
		}
		action := name + "." + module
		actions = append(actions, task.Action{Name: action, After: after, Class: task.Compile, Command: c.Command(swiftc, env.Workspace, args...)})
		after = []string{action}
	}
	linkMap := filepath.Join(directory, "SwiftJava.map")
	link, err := c.SharedLink(filepath.Join(stage, library), linkMap)
	if err != nil {
		return err
	}
	actions = append(actions, task.Action{Name: name + ".runtime", After: after, Command: c.Command(swiftc, env.Workspace, append(link, objects...)...)})
	if err := env.Execute(ctx, actions); err != nil {
		return err
	}
	if err := androidlink.CheckLinkMap(linkMap); err != nil {
		return err
	}
	for _, module := range names {
		file := module + ".swiftmodule"
		if err := swiftpmstage.CopyFile(filepath.Join(modules, file), filepath.Join(stage, "modules", file), 0644); err != nil {
			return err
		}
	}
	return nil
}

// SharedLink selects the pinned Swift and NDK runtimes for an Android shared library.
func (c toolchain) SharedLink(output, linkMap string) ([]string, error) {
	return androidlink.SharedLink(c.SDKRoot, c.NDK, c.NDKTree, Triple, output, linkMap)
}
