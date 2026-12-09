// Package vulkan generates the Swift Vulkan bindings from the pinned registry.
package vulkan

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/vulkan"

const (
	generator = "swift-vulkan/Tools/VulkanGen"
	registry  = "swift-vulkan/third-party/vk.xml"
	format    = ".swift-format"
	// Committed is the checked-in copy of the generated bindings.
	Committed = "swift-vulkan/Sources/Vulkan/Vulkan.swift"
)

// Generate compiles the generator, runs it over the registry, and formats the
// result under the repository's formatting contract, so the output is
// byte-identical to the copy a developer commits.
func Generate(name string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Recipe:  recipe,
		Outputs: []string{"bindings"},
		Tools:   []string{"swift"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{generator, registry, format})
			return identity.Inputs{Sources: sources}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			sources, err := filepath.Glob(filepath.Join(env.Workspace, generator, "*.swift"))
			if err != nil || len(sources) == 0 {
				return nil, fmt.Errorf("no Swift sources in %s", generator)
			}
			executable := filepath.Join(directory, "VulkanGen")
			bindings := filepath.Join(directory, "bindings")
			variables := os.Environ()
			command := func(path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: env.Workspace, Env: variables}
			}
			err = env.Execute(ctx, []task.Action{
				{
					Name:    name + ".compile",
					Command: command("/usr/bin/xcrun", append([]string{"swiftc", "-O", "-module-name", "VulkanGen", "-o", executable}, sources...)...),
				},
				{
					Name: name + ".bindings", After: []string{name + ".compile"},
					Command: command(executable, filepath.Join(env.Workspace, registry), bindings, "1"),
				},
				{
					Name: name + ".format", After: []string{name + ".bindings"},
					Command: command("/usr/bin/xcrun", "swift-format", "format", "--in-place", "--configuration", filepath.Join(env.Workspace, format), bindings),
				},
			})
			return map[string]string{"bindings": bindings}, err
		},
	}
}
