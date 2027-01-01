// Package vulkan generates the Swift Vulkan bindings from the pinned registry.
package vulkan

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/hostswift"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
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
// result under the repository's formatting contract, on whichever host runs
// it. Its tree holds the bindings at their checkout path.
func Generate(name string) task.Task {
	return hostswift.Reads(task.Task{
		Name:    name,
		Recipe:  recipe,
		Outputs: []string{"tree"},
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
			toolchain, err := hostswift.Open(ctx, env, directory)
			if err != nil {
				return nil, err
			}
			compile, err := toolchain.Command(env.Workspace, "swiftc", append([]string{
				"-O", "-module-name", "VulkanGen",
				"-module-cache-path", filepath.Join(directory, "module-cache"), "-o", executable,
			}, sources...)...)
			if err != nil {
				return nil, err
			}
			formatted, err := toolchain.Command(env.Workspace, "swift-format",
				"format", "--in-place", "--configuration", filepath.Join(env.Workspace, format), bindings)
			if err != nil {
				return nil, err
			}
			err = env.Execute(ctx, []task.Action{
				{Name: name + ".compile", Command: compile},
				{
					Name: name + ".fixtures", After: []string{name + ".compile"},
					Command: toolchain.Run(env.Workspace, executable, "--check", directory),
				},
				{
					Name: name + ".bindings", After: []string{name + ".fixtures"},
					Command: toolchain.Run(env.Workspace, executable, registry, bindings, version, filepath.Join(headers, "vulkan_core.h")),
				},
				{Name: name + ".format", After: []string{name + ".bindings"}, Command: formatted},
			})
			if err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	})
}
