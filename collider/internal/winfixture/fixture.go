// Package winfixture builds and runs a small program with everything the
// Windows role's toolchains do for a product: C++ over the standard library,
// Swift and C++ calling each other, Foundation, Swift concurrency and Swift
// Testing, whose macros the compiler loads. It judges the role, not Bitmeadow,
// and runs under the checks the role's tests do: the C++ standard library's
// own, in Swift and C++ alike.
package winfixture

import (
	"context"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

// Name is the lane that runs the fixture's tests.
const Name = "test.fixture." + role.Windows

const sources = "integration-tests/windows-toolchain"

// Task builds the fixture and runs its tests, each in the role's container.
func Task() task.Task {
	return task.Task{
		Name: Name, Role: role.Windows, Configuration: "release", Tools: winroot.Tools,
		Recipe: identity.Module + "/internal/winfixture", Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			files, err := identity.GitSources(ctx, env.Workspace, []string{sources})
			return identity.Inputs{Sources: files}, err
		},
		Run: run,
	}
}

func run(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
	installation, err := winroot.Locate(env.Baseline)
	if err != nil {
		return nil, err
	}
	root, environment, err := installation.Action(directory)
	if err != nil {
		return nil, err
	}
	source := filepath.Join(env.Workspace, filepath.FromSlash(sources))
	root.Read(source)
	testing := installation.Testing()

	var actions []task.Action
	step := func(label, class, tool string, arguments ...string) {
		action := task.Action{Name: Name + "." + label, Class: class, Command: process.Command{
			Path: tool, Args: arguments, Dir: directory, Env: environment, Isolated: true, Root: root,
		}}
		if len(actions) > 0 {
			action.After = []string{actions[len(actions)-1].Name}
		}
		actions = append(actions, action)
	}
	swift := func(module string, arguments ...string) []string {
		flags := append(installation.Layout().SwiftFlags(), installation.SwiftReproducible(env.Workspace, directory)...)
		flags = append(flags, installation.SwiftChecked()...)
		flags = append(flags, "-swift-version", "6", "-O", "-wmo", "-parse-as-library", "-static", "-c",
			"-cxx-interoperability-mode=default", "-module-name", module, "-o", module+".obj")
		return append(flags, arguments...)
	}
	step("counting", task.Compile, installation.Tool("swiftc"), swift("Counting",
		"-emit-module", "-emit-module-path", "Counting.swiftmodule", "-emit-clang-header-path", "Counting-Swift.h",
		filepath.Join(source, "Counting.swift"))...)
	clang := append(installation.Layout().ClangFlags(), installation.ClangReproducible(env.Workspace, directory)...)
	clang = append(clang, installation.ClangChecked()...)
	step("text", task.Compile, installation.Tool("clang++"), append(clang, "-c", "-std=c++20", "-O2", "-Wall", "-Werror",
		"-isystem", installation.CxxHeaders(), "-I", directory, "-I", filepath.Join(source, "Text", "include"),
		filepath.Join(source, "Text", "text.cpp"), "-o", "text.obj")...)
	step("tests", task.Compile, installation.Tool("swiftc"), swift("ToolchainTests",
		append(testing.Compile, "-I", filepath.Join(source, "Text", "include"), filepath.Join(source, "ToolchainTests.swift"))...)...)
	link := append(installation.Layout().SwiftFlags(), testing.Link...)
	link = append(link, installation.LinkReproducible()...)
	step("link", task.Link, installation.Tool("swiftc"), append(link, "Counting.obj", "text.obj", "ToolchainTests.obj", "-o", "ToolchainTests.exe")...)
	// The program finds Swift Testing's library as it finds the runtime's.
	environment = winroot.Search(environment, testing.Libraries)
	step("run", task.Test, filepath.Join(directory, "ToolchainTests.exe"))
	if err := env.Execute(ctx, actions); err != nil {
		return nil, err
	}
	record := filepath.Join(directory, "record")
	return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
}
