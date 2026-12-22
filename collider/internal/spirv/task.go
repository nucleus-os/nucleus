// Package spirv compiles Slang shaders to SPIR-V for Vulkan with the pinned
// Slang, using the same options as the SDK's NucleusShaders plugin, and
// writes the modules into Swift a test module embeds, beside the same
// shaders' Metal source.
package spirv

import (
	"context"
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/slang"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Set is a group of shaders that one Swift file embeds.
type Set struct {
	// Output is the Swift file, relative to the checkout.
	Output string
	// Type is the Swift enum that holds the modules by entry name.
	Type string
	// Source is the Slang file that holds every entry point.
	Source  string
	Entries []string
	// Include is the directory of the headers the sources include.
	Include string
	// Metal is the Metal source of the same entry points, embedded for the
	// device to compile. It includes only MetalHeader, from Include.
	Metal, MetalHeader string
}

// GPUView are the shaders of the GPU view's tests. They include the header
// the SDK ships.
var GPUView = Set{
	Output:  "integration-tests/gpu-view/Support/GPUViewTestSupport/GPUViewShaderModules.swift",
	Type:    "GPUViewShaderModules",
	Source:  "integration-tests/gpu-view/Shaders/view.slang",
	Entries: []string{"fillVertex", "fillFragment"},
	Include: "sdk/package/Shaders",
	Metal:   "integration-tests/gpu-view/Shaders/view.metal", MetalHeader: "NucleusGPUView.h",
}

const recipe = identity.Module + "/internal/spirv"

// Generate compiles set's shaders into its Swift file.
func Generate(name string, set Set) task.Task {
	return task.Task{
		Name: name, Role: role.Linux, Recipe: recipe,
		Needs: []string{slang.Linux}, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			found, err := identity.GitSources(ctx, env.Workspace, []string{set.Source, set.Metal, set.Include})
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(slang.Linux, "archive")
			arguments := append([]string{set.Output, set.Type, set.Source, set.Include, set.Metal, set.MetalHeader}, set.Entries...)
			return identity.Inputs{Arguments: arguments, Sources: found, Consumed: map[string]string{"slang": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			bundle, err := env.Fetch(ctx, slang.Linux, "archive")
			if err != nil {
				return nil, err
			}
			tools, objects := filepath.Join(directory, "tools"), filepath.Join(directory, "objects")
			for _, path := range []string{tools, objects} {
				if err := os.Mkdir(path, 0755); err != nil {
					return nil, err
				}
			}
			if err := sdk.ExtractBundle(bundle, tools, slang.Bundle); err != nil {
				return nil, err
			}
			var actions []task.Action
			for _, entry := range set.Entries {
				actions = append(actions, task.Action{
					Name: name + "." + entry, Class: task.Compile,
					Command: process.Command{
						Path: filepath.Join(tools, slang.Bundle, "bin", "slangc"), Dir: env.Workspace,
						Args: []string{set.Source, "-entry", entry, "-target", "spirv", "-profile", "spirv_1_5",
							"-matrix-layout-column-major", "-I", set.Include, "-o", filepath.Join(objects, entry+".spv")},
					},
				})
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			modules := map[string][]byte{}
			for _, entry := range set.Entries {
				if modules[entry], err = os.ReadFile(filepath.Join(objects, entry+".spv")); err != nil {
					return nil, err
				}
			}
			metal, err := metalSource(env.Workspace, set)
			if err != nil {
				return nil, err
			}
			text, err := Swift(name, set, modules, metal)
			if err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "stage")
			destination := filepath.Join(stage, set.Output)
			if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
				return nil, err
			}
			if err := os.WriteFile(destination, []byte(text), 0644); err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	}
}

// metalSource is set's Metal source with its header in place of the include,
// for a device compiles a string without a search path.
func metalSource(workspace string, set Set) (string, error) {
	source, err := os.ReadFile(filepath.Join(workspace, set.Metal))
	if err != nil {
		return "", err
	}
	header, err := os.ReadFile(filepath.Join(workspace, set.Include, set.MetalHeader))
	if err != nil {
		return "", err
	}
	include := fmt.Sprintf("#include %q\n", set.MetalHeader)
	if strings.Count(string(source), include) != 1 {
		return "", fmt.Errorf("%s does not include %s once", set.Metal, set.MetalHeader)
	}
	return strings.Replace(string(source), include, string(header), 1), nil
}

// Swift is the file that embeds modules, keyed by entry point, and the Metal
// source. Its first line exempts it from the formatter.
func Swift(name string, set Set, modules map[string][]byte, metal string) (string, error) {
	var out strings.Builder
	fmt.Fprintf(&out, "// Generated by collider generate %s. Do not edit.\n", strings.TrimSuffix(name, ".generate"))
	fmt.Fprintf(&out, "\n/// The shaders of %s.\npackage enum %s {\n", filepath.Dir(set.Source), set.Type)
	out.WriteString("    #if os(macOS)\n    package static let metal = #\"\"\"\n")
	for line := range strings.Lines(metal) {
		if strings.TrimSpace(line) != "" {
			out.WriteString("        ")
		}
		out.WriteString(line)
	}
	out.WriteString("        \"\"\"#\n    #else\n    /// SPIR-V modules by entry point.\n")
	out.WriteString("    package static let spirv: [String: [UInt32]] = [\n")
	for _, entry := range set.Entries {
		module := modules[entry]
		if len(module) == 0 || len(module)%4 != 0 {
			return "", fmt.Errorf("%s compiled to %d bytes, which is no SPIR-V module", entry, len(module))
		}
		fmt.Fprintf(&out, "        %q: [", entry)
		for i := 0; i < len(module); i += 4 {
			if i%32 == 0 {
				out.WriteString("\n            ")
			} else {
				out.WriteString(" ")
			}
			fmt.Fprintf(&out, "0x%08x,", binary.LittleEndian.Uint32(module[i:]))
		}
		out.WriteString("\n        ],\n")
	}
	out.WriteString("    ]\n    #endif\n}\n")
	return out.String(), nil
}
