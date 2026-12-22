package windowssdk

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/supervise"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/winroot"
)

// NativeConsumer tests SwiftPM's binary target handling with the installed
// Windows toolchain. Both build configurations use the same packaged archive.
func NativeConsumer(name, slice string) task.Task {
	const source = "integration-tests/sdk-consumer/Sources/WindowsConsumer/WindowsConsumer.swift"
	return task.Task{
		Name: name, Role: role.Windows, Group: "sdk", Configuration: "sdk", Needs: []string{slice},
		Recipe: identity.Module + "/internal/windowssdk", Tools: winroot.Tools, Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			pkg, err := env.Digest(slice, "package")
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{source})
			return identity.Inputs{Sources: sources, Consumed: map[string]string{"package": pkg}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			pkg, err := env.Fetch(ctx, slice, "package")
			if err != nil {
				return nil, err
			}
			if err := archive.Extract(pkg, filepath.Join(directory, "sdk")); err != nil {
				return nil, err
			}
			client := filepath.Join(directory, "client")
			sources := filepath.Join(client, "Sources", "WindowsConsumer")
			if err := os.MkdirAll(sources, 0755); err != nil {
				return nil, err
			}
			if err := sdk.CopyFile(filepath.Join(env.Workspace, source), filepath.Join(sources, "WindowsConsumer.swift")); err != nil {
				return nil, err
			}
			const manifest = `// swift-tools-version: 6.4
import PackageDescription
let package = Package(
    name: "WindowsConsumer",
    dependencies: [.package(path: "../sdk")],
    targets: [.executableTarget(name: "WindowsConsumer",
        dependencies: [.product(name: "Nucleus", package: "sdk"), .product(name: "NucleusGPUView", package: "sdk")],
        swiftSettings: [.interoperabilityMode(.Cxx)])],
    cxxLanguageStandard: .cxx20)
`
			if err := os.WriteFile(filepath.Join(client, "Package.swift"), []byte(manifest), 0644); err != nil {
				return nil, err
			}
			installation, err := winroot.Locate(env.Baseline)
			if err != nil {
				return nil, err
			}
			_, variables, err := installation.Action(directory)
			if err != nil {
				return nil, err
			}
			// Like the macOS consumer, exercise SwiftPM's own build service
			// as a stock developer tool. Its compiler subprocesses have
			// faulted with invalid handles inside the Windows AppContainer.
			// The package and all SwiftPM state remain local to this check.
			state := filepath.Join(directory, "swiftpm-state")
			isolation := []string{
				"--cache-path", filepath.Join(state, "cache"),
				"--config-path", filepath.Join(state, "configuration"),
				"--security-path", filepath.Join(state, "security"),
				"--disable-dependency-cache",
			}
			command := process.Command{
				Path: installation.Tool("swift"), Dir: client,
				Env: append(variables, "SWIFT_BACKTRACE=enable=yes,interactive=no,color=no,threads=crashed"),
			}
			// Swift Build discovers the latest installed Visual Studio toolset,
			// regardless of VCToolsInstallDir. Select the same compatible
			// toolset as our compiler role, without any SDK-specific flags.
			var toolset []string
			for _, flag := range installation.Layout().SwiftToolsetFlags() {
				toolset = append(toolset, "-Xswiftc", flag)
			}
			arguments := func(head []string, tail ...string) []string {
				return slices.Concat(head, isolation, tail)
			}
			// Keep SwiftPM's dependency resolution, compilation and
			// application execution independently observable. Give the
			// installed toolchain time to load SDK interfaces while
			// bounding hangs inside any one stage.
			actions := []task.Action{
				consumerAction(name+".resolve", task.Compile, command, 2*time.Minute, arguments([]string{"package", "resolve"}, "--verbose")...),
			}
			for _, configuration := range []string{"debug", "release"} {
				actions = append(actions,
					consumerAction(name+".build-"+configuration, task.Compile, command, 10*time.Minute,
						arguments([]string{"build"}, append(slices.Clone(toolset), "--verbose", "--configuration", configuration, "--product", "WindowsConsumer")...)...),
					consumerAction(name+".run-"+configuration, task.Test, command, time.Minute,
						arguments([]string{"run"}, append(slices.Clone(toolset), "--skip-build", "--configuration", configuration, "WindowsConsumer", "--layout-check")...)...),
				)
			}
			for i := 1; i < len(actions); i++ {
				actions[i].After = []string{actions[i-1].Name}
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			record := filepath.Join(directory, "record")
			return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
		},
	}
}

// A timeout is scoped to this command. The session remains available to
// report other actions and publish the products that already succeeded.
func consumerAction(name, class string, command process.Command, limit time.Duration, args ...string) task.Action {
	command.Args = args
	return task.Action{
		Name: name, Class: class,
		Func: func(ctx context.Context, log io.Writer) error {
			ctx, cancel := context.WithTimeout(ctx, limit)
			defer cancel()
			fmt.Fprintf(log, "$ swift %v\n", args)
			runner := supervise.Runner{Silence: 4 * time.Minute}
			_, err := runner.Run(ctx, command, log)
			if ctx.Err() == context.DeadlineExceeded {
				return fmt.Errorf("%s exceeded %s: %w", name, limit, ctx.Err())
			}
			return err
		},
	}
}
