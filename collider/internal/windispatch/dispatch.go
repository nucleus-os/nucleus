// Package windispatch builds the experimental Windows Dispatch product on
// Linux. The Microsoft SDK stays in the provisioned checkout.
package windispatch

import (
	"context"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wincross"
)

const (
	// Desktop holds Dispatch's DLLs and import libraries.
	Desktop = "dispatch.windows-x86_64.desktop"

	// SwiftVersion matches the Windows SDK used by the probes.
	SwiftVersion = "6.4.4"

	target = "x86_64-unknown-windows-msvc"
	tag    = "swift-" + SwiftVersion + "-RELEASE"
	url    = "https://codeload.github.com/swiftlang/swift-corelibs-libdispatch/tar.gz/refs/tags/" + tag
	sum    = "77cb9236fcd365f4c9c36d774e03dc0e1c4de08cb151533d4bdce93dadf6fea9"
	patch  = "collider/internal/windispatch/main.patch"
)

// Task builds Desktop.
func Task() task.Task {
	// The compilers and build tools are the environment's. The Microsoft
	// SDK is this checkout's own, and its digest a fact of this host.
	return linuxroot.System.Reads(task.Task{
		Name: Desktop, Role: role.Linux, Target: target, Configuration: "release",
		Recipe: identity.Module + "/internal/windispatch", Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{patch})
			if err != nil {
				return identity.Inputs{}, err
			}
			if len(sources) != 1 {
				return identity.Inputs{}, fmt.Errorf("missing %s", patch)
			}
			sdk, err := wincross.Digest(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Arguments: []string{target, tag, sum}, Sources: sources,
				Tools: map[string]string{"windows-sdk": sdk},
			}, nil
		},
		Run: buildProduct,
	})
}

func buildProduct(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	source := filepath.Join(dir, "source")
	build := filepath.Join(dir, "build")
	lease, err := acquire.Fetch(ctx, url, sum)
	if err != nil {
		return nil, err
	}
	defer lease.Release()
	if err := os.MkdirAll(source, 0755); err != nil {
		return nil, err
	}
	if err := os.Mkdir(build, 0755); err != nil {
		return nil, err
	}
	// Fixed paths of the root keep CMake and COFF independent of the
	// checkout. Only the task directory is writable. The SDK and inputs
	// stay read-only.
	root, err := linuxroot.System.Root(ctx, env)
	if err != nil {
		return nil, err
	}
	root = root.With(
		process.Bind{Source: dir, Target: "/work", Writable: true},
		wincross.Bind(env.Workspace),
		process.Bind{Source: lease.Path, Target: "/source.tar.gz"},
		process.Bind{Source: filepath.Join(env.Workspace, patch), Target: "/main.patch"},
	)
	var actions []task.Action
	step := func(label, class, tool string, args ...string) {
		action := task.Action{Name: Desktop + "." + label, Class: class, Command: process.Command{
			Path: tool, Args: args, Dir: "/work/source", Isolated: true, Root: root,
			Env: []string{"PATH=/usr/lib/llvm-21/bin:/usr/bin", "HOME=/tmp", "LC_ALL=C"},
		}}
		if len(actions) > 0 {
			action.After = []string{actions[len(actions)-1].Name}
		}
		actions = append(actions, action)
	}
	step("extract", task.Generate, "/usr/bin/tar", "xf", "/source.tar.gz", "--strip-components=1")
	step("main.patch", task.Generate, "/usr/bin/patch", "--batch", "--fuzz=0", "-p1", "-i", "/main.patch")
	layout := wincross.Layout()
	flags, ld := "/Brepro", "/manifest:no /Brepro"
	for _, dir := range layout.Headers() {
		flags += " -imsvc \"" + dir + "\""
	}
	for _, dir := range layout.Libraries() {
		ld += " \"/libpath:" + dir + "\""
	}
	// The upstream DLL link uses mixed-case library names.
	for _, file := range []string{"AdvAPI32.lib", "ShLwApi.lib", "WinMM.lib"} {
		if err := os.Symlink(path.Join(layout.Libraries()[2], strings.ToLower(file)), filepath.Join(build, file)); err != nil {
			return nil, err
		}
	}
	ld += " /libpath:/work/build"
	step("configure", task.Generate, "/usr/bin/cmake", "-G", "Ninja",
		"-S", "/work/source", "-B", "/work/build",
		"-DCMAKE_TRY_COMPILE_CONFIGURATION=Release", "-DCMAKE_BUILD_TYPE=Release",
		"-DCMAKE_SYSTEM_NAME=Windows", "-DCMAKE_SYSTEM_PROCESSOR=AMD64",
		"-DCMAKE_EXE_LINKER_FLAGS="+ld, "-DCMAKE_SHARED_LINKER_FLAGS="+ld,
		"-DCMAKE_C_COMPILER=clang-cl", "-DCMAKE_CXX_COMPILER=clang-cl",
		"-DCMAKE_C_COMPILER_TARGET="+target, "-DCMAKE_CXX_COMPILER_TARGET="+target,
		"-DCMAKE_AR=/usr/bin/llvm-lib-21", "-DCMAKE_RC_COMPILER=/usr/bin/llvm-rc-21",
		"-DCMAKE_MT=/usr/bin/llvm-mt-21", "-DCMAKE_LINKER=/usr/bin/lld-link-21",
		"-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL",
		"-DCMAKE_C_FLAGS="+flags, "-DCMAKE_CXX_FLAGS="+flags,
		"-DBUILD_SHARED_LIBS=ON", "-DBUILD_TESTING=OFF", "-DENABLE_SWIFT=OFF")
	step("compile", task.Compile, "/usr/bin/cmake", "--build", "/work/build", "--target", "dispatch", "BlocksRuntime", "--parallel", "2")
	if err := env.Execute(ctx, actions); err != nil {
		return nil, err
	}
	stage, tree := filepath.Join(dir, "stage"), filepath.Join(dir, "tree")
	if err := stageProduct(source, build, stage); err != nil {
		return nil, err
	}
	return map[string]string{"tree": tree}, archive.Write(stage, tree)
}

// Keep the compiler's SDK search paths, build intermediates and library
// aliases out of the product. Private Dispatch headers include one another
// through dispatch/ and are used only by the Windows run-loop adapter.
func stageProduct(source, build, stage string) error {
	add := func(path, dest string) error {
		to := filepath.Join(stage, dest, filepath.Base(path))
		if err := os.MkdirAll(filepath.Dir(to), 0755); err != nil {
			return err
		}
		return os.Link(path, to)
	}
	if err := add(filepath.Join(source, "LICENSE"), ""); err != nil {
		return err
	}
	for dir, dest := range map[string]string{
		"dispatch": "dispatch", "private": "dispatch", "os": "os", "src/BlocksRuntime": "",
	} {
		headers, err := filepath.Glob(filepath.Join(source, dir, "*.h"))
		if err != nil || len(headers) == 0 {
			return fmt.Errorf("missing Dispatch headers in %s", dir)
		}
		for _, header := range headers {
			if err := add(header, filepath.Join("include", dest)); err != nil {
				return err
			}
		}
	}
	for _, file := range []string{"src/dispatch.lib", "src/BlocksRuntime/BlocksRuntime.lib"} {
		if err := add(filepath.Join(build, file), "lib"); err != nil {
			return err
		}
	}
	for _, file := range []string{"dispatch.dll", "BlocksRuntime.dll"} {
		if err := add(filepath.Join(build, file), "bin"); err != nil {
			return err
		}
	}
	return nil
}
