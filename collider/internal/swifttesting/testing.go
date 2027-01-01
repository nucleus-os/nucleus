// Package swifttesting builds Swift Testing as static archives. Swift's
// Linux toolchains ship its shared library alone, and a program that holds
// the Swift runtime cannot load a library that brings a second one.
package swifttesting

import (
	"context"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// The source is the release of the toolchain's own compiler, whose macro
// plugin expands @Test into calls to this library. The build fails when
// the two versions differ: move the revision with the toolchain.
const (
	repository = "https://github.com/swiftlang/swift-testing"
	revision   = "e8fb4ac7ece3c3ec57adf70afacbb9ee811290dc" // swift-6.4.4-RELEASE
)

// Static names the task, whose tree holds the modules and the archives.
const Static = "swift-testing.static." + role.Linux

const sameVersion = `version=$(head -n 1 source/VERSION.txt)
swiftc --version 2>&1 | grep -qF "Swift version $version " && exit
echo "Swift Testing $version does not match the toolchain; move swifttesting's revision:" >&2
swiftc --version >&2
exit 1`

// Task builds the archives as upstream's own static configuration does,
// which leaves out interoperation with XCTest.
func Task() task.Task {
	return linuxroot.Compile.Reads(task.Task{
		Name: Static, Role: role.Linux, Recipe: identity.Module + "/internal/swifttesting", Outputs: []string{"tree"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{repository, revision}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := acquire.ExportCommit(ctx, repository, revision, filepath.Join(directory, "source")); err != nil {
				return nil, err
			}
			root, err := linuxroot.Compile.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			root.Write(directory)
			var actions []task.Action
			step := func(label, class, tool string, args ...string) {
				action := task.Action{Name: Static + "." + label, Class: class, Command: process.Command{
					Path: tool, Args: args, Env: linuxroot.SwiftVariables(), Dir: directory, Isolated: true, Root: root,
				}}
				if len(actions) > 0 {
					action.After = []string{actions[len(actions)-1].Name}
				}
				actions = append(actions, action)
			}
			step("version", task.Generate, "/bin/sh", "-c", sameVersion)
			step("configure", task.Generate, "/usr/bin/cmake", "-S", "source", "-B", "build", "-G", "Ninja",
				"-DCMAKE_BUILD_TYPE=Release", "-DBUILD_SHARED_LIBS=OFF", "-DCMAKE_INSTALL_PREFIX="+filepath.Join(directory, "install"),
				"-DCMAKE_INSTALL_LIBDIR=lib",
				"-DCMAKE_Swift_COMPILER="+linuxroot.SwiftBin+"/swiftc", "-DCMAKE_CXX_COMPILER="+linuxroot.SwiftBin+"/clang++",
				"-DCMAKE_AR="+linuxroot.SwiftBin+"/llvm-ar", "-DCMAKE_Swift_FLAGS=-static-stdlib",
				"-DSwiftTesting_MACRO="+linuxroot.SwiftRoot+"/usr/lib/swift/host/plugins/libTestingMacros.so")
			step("build", task.Compile, "/usr/bin/cmake", "--build", "build", "--parallel", "4")
			step("install", task.Generate, "/usr/bin/cmake", "--install", "build")
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(filepath.Join(directory, "install", "lib", "swift_static", "linux"), output)
		},
	})
}
