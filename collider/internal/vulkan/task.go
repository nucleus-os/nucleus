// Package vulkan generates the Swift Vulkan bindings from the pinned registry.
package vulkan

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/vulkan"

const (
	generator = "bindings/vulkan/Tools/VulkanGen"
	headers   = "bindings/vulkan/Sources/VulkanC/vulkan"
	version   = "bindings/vulkan/third-party/VULKAN_HEADERS_VERSION"
	registry  = "bindings/vulkan/third-party/vk.xml"
	format    = ".swift-format"
	// Bindings is the checked-in path of the generated bindings.
	Bindings = "bindings/vulkan/Sources/Vulkan/Vulkan.swift"
)

// Generate compiles the generator, runs it over the registry, and formats the
// result under the repository's formatting contract. Its tree holds the
// bindings at their checkout path.
func Generate(name string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Tools:   []string{"swift"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{generator, registry, headers, version, format})
			return identity.Inputs{Sources: sources}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			sources, err := filepath.Glob(filepath.Join(env.Workspace, generator, "*.swift"))
			if err != nil || len(sources) == 0 {
				return nil, fmt.Errorf("no Swift sources in %s", generator)
			}
			executable := filepath.Join(directory, "VulkanGen")
			stage := filepath.Join(directory, "stage")
			bindings := filepath.Join(stage, Bindings)
			if err := os.MkdirAll(filepath.Dir(bindings), 0755); err != nil {
				return nil, err
			}
			// The role's compiler and formatter run by path under a profile
			// that shows the checkout to read, and so does the generator
			// they build.
			xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
			if err != nil {
				return nil, err
			}
			root, variables, err := xcode.Action(directory)
			if err != nil {
				return nil, err
			}
			root.Read(env.Workspace)
			swiftc, err := xcode.Tool("swiftc")
			if err != nil {
				return nil, err
			}
			formatter, err := xcode.Tool("swift-format")
			if err != nil {
				return nil, err
			}
			command := func(path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: env.Workspace, Env: variables, Isolated: true, Root: root}
			}
			compile := []string{
				"-O", "-module-name", "VulkanGen", "-sdk", xcode.SDK,
				"-module-cache-path", filepath.Join(directory, "module-cache"), "-o", executable,
			}
			err = env.Execute(ctx, []task.Action{
				{
					Name:    name + ".compile",
					Command: command(swiftc, append(compile, sources...)...),
				},
				{
					Name: name + ".fixtures", After: []string{name + ".compile"},
					Command: command(executable, "--check", directory),
				},
				{
					Name: name + ".bindings", After: []string{name + ".fixtures"},
					Command: command(executable, registry, bindings, version, filepath.Join(headers, "vulkan_core.h")),
				},
				{
					Name: name + ".format", After: []string{name + ".bindings"},
					Command: command(formatter, "format", "--in-place", "--configuration", filepath.Join(env.Workspace, format), bindings),
				},
			})
			if err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	}
}
