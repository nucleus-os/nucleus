// Package linuxroot names the environment trees a Linux action's root is
// made from and builds that root for a recipe. The assembler that produces
// the trees is its own recipe: a consumer keys on a tree's bytes, not on
// how they were put together.
package linuxroot

import (
	"context"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// The tasks whose trees layer a root's usr and etc.
const (
	// Runtime holds the shell, the core utilities, the accounts every root
	// has, the C and C++ runtime libraries, and the shared libraries the
	// Swift toolchain's programs and the Swift runtime load.
	Runtime = "environment.runtime"
	// Compiler holds what a compiler needs of the system: the linker, the
	// C library's headers, and the one GCC installation whose C++ library
	// and start files every Clang uses.
	Compiler = "environment.compiler"
	// Native holds the headers and libraries of the system packages the
	// frameworks compile and link against.
	Native = "environment.native"
	// LLVM holds the distribution's Clang, LLD and LLVM tools.
	LLVM = "environment.llvm"
	// Tools holds the build tools: CMake, Ninja, Meson, pkg-config, Git
	// and Python.
	Tools = "environment.tools"
	// Test holds what an isolated test starts and loads: the message bus,
	// the accessibility registry, Xwayland and Mesa's software drivers.
	Test = "environment.test"
)

// Swift is the task whose tree is the Swift toolchain, and SwiftRoot where
// every root mounts it: a compiler writes its own path into what it
// produces, so the path is the same on every host.
const (
	Swift     = "environment.swift"
	SwiftRoot = "/opt/swift"
	SwiftBin  = SwiftRoot + "/usr/bin"
)

// Environment is what a recipe's actions can see of the system: the trees
// layered as the root's usr and etc, the lowest first, and the trees
// mounted whole at a path.
type Environment struct {
	Layers []string
	Mounts []Mount
}

// Mount places a task's tree at a path of the root.
type Mount struct{ Task, Target string }

// Compile is the environment of an action that compiles or links with the
// Swift toolchain against the system libraries.
var Compile = Environment{
	Layers: []string{Runtime, Compiler, Native, Tools},
	Mounts: []Mount{{Task: Swift, Target: SwiftRoot}},
}

// System is the environment of an action that compiles with the
// distribution's own Clang. It holds no Swift toolchain, whose clang of the
// same name would otherwise be found first.
var System = Environment{Layers: []string{Runtime, Compiler, Native, LLVM, Tools}}

// TestRun is the environment of a test that needs nothing of the host: the
// Swift runtime it loads, and the services and software drivers it starts.
var TestRun = Environment{
	Layers: []string{Runtime, Test},
	Mounts: []Mount{{Task: Swift, Target: SwiftRoot}},
}

// Tasks are the producers the environment reads, which a consumer needs and
// keys on.
func (environment Environment) Tasks() []string {
	tasks := append([]string{}, environment.Layers...)
	for _, mount := range environment.Mounts {
		tasks = append(tasks, mount.Task)
	}
	return tasks
}

// Consume records the digest of every tree of the environment in consumed.
func (environment Environment) Consume(env *task.Env, consumed map[string]string) error {
	for _, producer := range environment.Tasks() {
		digest, err := env.Digest(producer, "tree")
		if err != nil {
			return err
		}
		consumed[producer+".tree"] = digest
	}
	return nil
}

// Root leases the environment's trees and returns the root they make. It
// shows nothing of the host: the recipe adds what its actions read and
// write.
func (environment Environment) Root(ctx context.Context, env *task.Env) (*process.Root, error) {
	root := &process.Root{}
	for _, layer := range environment.Layers {
		tree, err := env.Environment(ctx, layer)
		if err != nil {
			return nil, err
		}
		root.Trees = append(root.Trees, tree)
	}
	for _, mount := range environment.Mounts {
		tree, err := env.Environment(ctx, mount.Task)
		if err != nil {
			return nil, err
		}
		root.Binds = append(root.Binds, process.Bind{Source: tree, Target: mount.Target})
	}
	return root, nil
}
