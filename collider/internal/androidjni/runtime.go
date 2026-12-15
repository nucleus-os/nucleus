package androidjni

import (
	"context"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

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
	swiftResources := filepath.Join(c.SDKRoot, "swift-resources", "usr", "lib", "swift_static-aarch64")
	targetFlags := []string{"-target", Triple, "-sdk", filepath.Join(c.SDKRoot, "ndk-sysroot"),
		"-resource-dir", swiftResources, "-static-stdlib"}
	compile := append(slices.Clone(targetFlags), "-O", "-g", "-wmo", "-parse-as-library", "-DSWIFT_PACKAGE", "-disable-cmo",
		"-Xfrontend", "-disable-incremental-llvm-codegen", "-Xfrontend", "-no-clang-module-breadcrumbs",
		"-Xfrontend", "-no-serialize-debugging-options", "-avoid-emit-module-source-info",
		"-file-compilation-dir", "/nucleus", "-I", modules, "-I", filepath.Join(stage, "modules", "CSwiftJavaJNI"))
	for _, mapping := range c.debugMaps(env.Workspace) {
		compile = append(compile, "-debug-prefix-map", mapping)
	}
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
		actions = append(actions, task.Action{Name: action, After: after, Class: task.Compile, Command: process.Command{Path: swiftc, Dir: env.Workspace, Env: c.Variables, Args: args, Isolated: true}})
		after = []string{action}
	}
	// Link with the NDK's compiler runtime and linker, matching the
	// Android Swift SDK package build even on hosts with another Clang.
	llvm := filepath.Join(c.NDK, "toolchains", "llvm", "prebuilt", "linux-x86_64")
	resources, err := filepath.Glob(filepath.Join(llvm, "lib", "clang", "*"))
	if err != nil || len(resources) != 1 {
		return fmt.Errorf("expected one Clang resource directory under %s/lib/clang, found %v", llvm, resources)
	}
	link := []string{"-target", Triple, "-emit-library", "-static-stdlib",
		"-sysroot", filepath.Join(llvm, "sysroot"), "-resource-dir", swiftResources,
		"-Xclang-linker", "-resource-dir", "-Xclang-linker", resources[0],
		"-use-ld=lld", "-ld-path=" + filepath.Join(llvm, "bin", "ld.lld"),
		"-Xlinker", "--gc-sections", "-Xlinker", "-rpath", "-Xlinker", "$ORIGIN",
		"-Xlinker", "-z", "-Xlinker", "max-page-size=16384", "-Xlinker", "-soname", "-Xlinker", "libSwiftJava.so",
		"-o", filepath.Join(stage, "libSwiftJava.so")}
	actions = append(actions, task.Action{Name: name + ".runtime", After: after, Command: process.Command{Path: swiftc, Dir: env.Workspace, Env: c.Variables, Args: append(link, objects...), Isolated: true}})
	if err := env.Execute(ctx, actions); err != nil {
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
