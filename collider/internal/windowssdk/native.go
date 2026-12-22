package windowssdk

import (
	"context"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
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
        dependencies: [.product(name: "Nucleus", package: "sdk")],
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
			root, variables, err := installation.Action(directory)
			if err != nil {
				return nil, err
			}
			for _, configuration := range []string{"debug", "release"} {
				command := process.Command{
					Path: installation.Tool("swift"), Dir: client,
					Args: []string{"run", "--configuration", configuration, "WindowsConsumer", "--layout-check"},
					Env:  variables, Root: root, Isolated: true,
				}
				if err := env.Execute(ctx, []task.Action{{Name: name + "." + configuration, Class: task.Test, Command: command}}); err != nil {
					return nil, err
				}
			}
			record := filepath.Join(directory, "record")
			return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
		},
	}
}
