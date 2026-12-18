// Package windispatch builds the two experimental Windows Dispatch products
// on Linux. The Microsoft SDK stays in the provisioned checkout.
package windispatch

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const (
	Games   = "dispatch.windows-x86_64.games"
	Desktop = "dispatch.windows-x86_64.desktop"

	// SwiftVersion matches the Windows SDK and runtime sources used by the probes.
	SwiftVersion = "6.4.4"

	target = "x86_64-unknown-windows-msvc"
	tag    = "swift-" + SwiftVersion + "-RELEASE"
	url    = "https://codeload.github.com/swiftlang/swift-corelibs-libdispatch/tar.gz/refs/tags/" + tag
	sum    = "77cb9236fcd365f4c9c36d774e03dc0e1c4de08cb151533d4bdce93dadf6fea9"
	base   = "collider/internal/windispatch/"
	vc     = "ms/VC/Tools/MSVC/14.44.17.14/"
	kit    = "ms/Windows Kits/10/"
	um     = kit + "Lib/10.0.26100/um/x64"
)

var includes = []string{vc + "include", "crt/Include/10.0.26100.0/ucrt",
	kit + "Include/10.0.26100/shared", kit + "Include/10.0.26100/um", kit + "Include/10.0.26100/winrt"}
var libraries = []string{vc + "lib/x64", "crt/Lib/10.0.26100.0/ucrt/x64", um}

// Hash the installed search paths including the contents behind case aliases.
// A local SDK repair changes the key even if its version strings stay fixed.
func sdkDigest(root string) (string, error) {
	sdk, err := os.OpenRoot(root)
	if err != nil {
		return "", fmt.Errorf("provision the Windows SDK with TestWindowsProvision: %w", err)
	}
	defer sdk.Close()
	hash := sha256.New()
	for _, dir := range slices.Concat(includes, libraries) {
		err := fs.WalkDir(sdk.FS(), dir, func(name string, entry fs.DirEntry, err error) error {
			if err != nil || entry.IsDir() {
				return err
			}
			data, err := sdk.ReadFile(name)
			if err != nil {
				return err
			}
			fmt.Fprintf(hash, "%q %x\n", name, sha256.Sum256(data))
			return nil
		})
		if err != nil {
			return "", err
		}
	}
	return fmt.Sprintf("%x", hash.Sum(nil)), nil
}

func Tasks() []task.Task {
	return []task.Task{product(Games), product(Desktop)}
}

func product(name string) task.Task {
	patches := []string{base + "main.patch"}
	if name == Games {
		patches = append(patches, base+"games.patch")
	}
	// The compilers and build tools are the environment's. The Microsoft
	// SDK is this checkout's own, and its digest a fact of this host.
	return linuxroot.System.Reads(task.Task{
		Name: name, Role: role.Linux, Target: target, Configuration: "release",
		Recipe: identity.Module + "/internal/windispatch", Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, patches)
			if err != nil {
				return identity.Inputs{}, err
			}
			if len(sources) != len(patches) {
				return identity.Inputs{}, fmt.Errorf("missing Dispatch patch for %s", name)
			}
			sdk, err := sdkDigest(filepath.Join(env.Workspace, ".nucleus/windows-cross"))
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Arguments: []string{target, tag, sum}, Sources: sources,
				Tools: map[string]string{"windows-sdk": sdk},
			}, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			return buildProduct(ctx, env, dir, name, patches)
		},
	})
}

func buildProduct(ctx context.Context, env *task.Env, dir, name string, patches []string) (map[string]string, error) {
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
	binds := []process.Bind{
		{Source: dir, Target: "/work", Writable: true},
		{Source: filepath.Join(env.Workspace, ".nucleus/windows-cross"), Target: "/windows"},
		{Source: lease.Path, Target: "/source.tar.gz"},
	}
	for _, patch := range patches {
		binds = append(binds, process.Bind{Source: filepath.Join(env.Workspace, patch), Target: "/" + filepath.Base(patch)})
	}
	root = root.With(binds...)
	var actions []task.Action
	step := func(label, class, tool string, args ...string) {
		action := task.Action{Name: name + "." + label, Class: class, Command: process.Command{
			Path: tool, Args: args, Dir: "/work/source", Isolated: true, Root: root,
			Env: []string{"PATH=/usr/lib/llvm-21/bin:/usr/bin", "HOME=/tmp", "LC_ALL=C"},
		}}
		if len(actions) > 0 {
			action.After = []string{actions[len(actions)-1].Name}
		}
		actions = append(actions, action)
	}
	step("extract", task.Generate, "/usr/bin/tar", "xf", "/source.tar.gz", "--strip-components=1")
	for _, patch := range patches {
		step(filepath.Base(patch), task.Generate, "/usr/bin/patch", "--batch", "--fuzz=0", "-p1", "-i", "/"+filepath.Base(patch))
	}
	flags, ld := "/Brepro", "/manifest:no /Brepro"
	for _, dir := range includes {
		flags += " -imsvc \"/windows/" + dir + "\""
	}
	for _, dir := range libraries {
		ld += " \"/libpath:/windows/" + dir + "\""
	}
	shared := "OFF"
	if name == Games {
		flags += " /DWINAPI_FAMILY=WINAPI_FAMILY_GAMES"
	} else {
		shared = "ON"
		// The upstream DLL link uses mixed-case library names.
		for _, file := range []string{"AdvAPI32.lib", "ShLwApi.lib", "WinMM.lib"} {
			if err := os.Symlink("/windows/"+um+"/"+strings.ToLower(file), filepath.Join(build, file)); err != nil {
				return nil, err
			}
		}
		ld += " /libpath:/work/build"
	}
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
		"-DBUILD_SHARED_LIBS="+shared, "-DBUILD_TESTING=OFF", "-DENABLE_SWIFT=OFF")
	step("compile", task.Compile, "/usr/bin/cmake", "--build", "/work/build", "--target", "dispatch", "BlocksRuntime", "--parallel", "2")
	if err := env.Execute(ctx, actions); err != nil {
		return nil, err
	}
	stage, tree := filepath.Join(dir, "stage"), filepath.Join(dir, "tree")
	if err := stageProduct(source, build, stage, name == Desktop); err != nil {
		return nil, err
	}
	return map[string]string{"tree": tree}, archive.Write(stage, tree)
}

// Keep the compiler's SDK search paths, build intermediates and library
// aliases out of the product. Private Dispatch headers include one another
// through dispatch/ and are used only by the Windows run-loop adapter.
func stageProduct(source, build, stage string, shared bool) error {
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
	if shared {
		for _, file := range []string{"dispatch.dll", "BlocksRuntime.dll"} {
			if err := add(filepath.Join(build, file), "bin"); err != nil {
				return err
			}
		}
	}
	return nil
}
