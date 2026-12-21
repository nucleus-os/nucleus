package androidjni

import (
	"bytes"
	"context"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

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
	swiftResources := filepath.Join(c.SDKRoot, "swift-resources", "usr", "lib", "swift-aarch64")
	targetFlags := []string{"-target", Triple, "-sdk", filepath.Join(c.SDKRoot, "ndk-sysroot"),
		"-resource-dir", swiftResources}
	compile := append(slices.Clone(targetFlags), "-O", "-g", "-wmo", "-parse-as-library", "-DSWIFT_PACKAGE", "-disable-cmo",
		"-Xfrontend", "-disable-incremental-llvm-codegen", "-Xfrontend", "-no-clang-module-breadcrumbs",
		"-Xfrontend", "-no-serialize-debugging-options", "-avoid-emit-module-source-info",
		"-file-compilation-dir", "/nucleus", "-I", modules, "-I", filepath.Join(stage, "modules", "CSwiftJavaJNI"),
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
	link, err := c.SharedLink(filepath.Join(stage, "libSwiftJava.so"), linkMap)
	if err != nil {
		return err
	}
	actions = append(actions, task.Action{Name: name + ".runtime", After: after, Command: c.Command(swiftc, env.Workspace, append(link, objects...)...)})
	if err := env.Execute(ctx, actions); err != nil {
		return err
	}
	if err := CheckLinkMap(linkMap); err != nil {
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
	swiftResources := filepath.Join(c.SDKRoot, "swift-resources", "usr", "lib", "swift-aarch64")
	// Link with the NDK's compiler runtime and linker, matching the
	// Android Swift SDK package build.
	const prebuilt = "toolchains/llvm/prebuilt/linux-x86_64"
	llvm := filepath.Join(c.NDK, prebuilt)
	resources, err := filepath.Glob(filepath.Join(c.NDKTree, prebuilt, "lib", "clang", "*"))
	if err != nil || len(resources) != 1 {
		return nil, fmt.Errorf("expected one Clang resource directory under the NDK's %s/lib/clang, found %v", prebuilt, resources)
	}
	link := []string{"-Xlinker", "-Map=" + linkMap, "-target", Triple, "-emit-library",
		"-sysroot", filepath.Join(llvm, "sysroot"), "-resource-dir", swiftResources,
		"-Xclang-linker", "-resource-dir", "-Xclang-linker", filepath.Join(llvm, "lib", "clang", filepath.Base(resources[0])),
		"-use-ld=lld", "-ld-path=" + filepath.Join(llvm, "bin", "ld.lld"),
		"-Xlinker", "--gc-sections", "-Xlinker", "-rpath", "-Xlinker", "$ORIGIN",
		"-Xlinker", "-z", "-Xlinker", "max-page-size=16384", "-Xlinker", "-soname", "-Xlinker", filepath.Base(output),
		"-o", output}
	return link, nil
}

// CheckLinkMap rejects static Swift runtime members before debug symbols are stripped.
func CheckLinkMap(path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if len(data) == 0 || bytes.Contains(data, []byte("libswiftCore.a(")) || bytes.Contains(data, []byte("libswift_Concurrency.a(")) {
		return fmt.Errorf("expected shared Swift runtime in %s", path)
	}
	return nil
}
