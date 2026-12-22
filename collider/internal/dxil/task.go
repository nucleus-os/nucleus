// Package dxil compiles Slang shaders to signed DXIL for Direct3D 12 on the
// Linux role, with the pinned Slang and Microsoft's Linux DXC, and writes
// the containers into Swift a module embeds. Direct3D 12 rejects DXIL that
// DXC's validator has not signed; slangc runs DXC, which validates and
// signs what it compiles.
package dxil

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/slang"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Compiler is DXC 1.10.2611 for Linux x86-64. Its libdxcompiler compiles
// and its libdxil validates and signs.
var Compiler = struct{ URL, SHA256 string }{
	URL:    "https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.10.2611/linux_dxc_2026_11_25.x86_x64.tar.gz",
	SHA256: "71ee050836a94a9086dd8dfae37c7aa82e7bec55743f4601c3c38d6fb648f005",
}

// Profile is the shader model every stage targets: the lowest Direct3D 12
// accepts for DXIL, which every Direct3D 12 driver supports.
const Profile = "sm_6_0"

// Shader is one entry point of a Slang source.
type Shader struct {
	Source string
	Entry  string
}

// Set is a group of shaders that one Swift file embeds.
type Set struct {
	// Output is the Swift file, relative to the checkout.
	Output string
	// Type is the Swift enum that holds the containers by entry name.
	Type    string
	Shaders []Shader
	// Include is the directory of the headers the sources include, if any.
	Include string
	// WindowsOnly omits the containers from builds for other platforms.
	WindowsOnly bool
}

// Scenes are the Direct3D 12 tests' shaders.
var Scenes = Set{
	Output: "integration-tests/windows-gpu/Sources/D3D12Scenes/SceneShaders.swift",
	Type:   "SceneShaders",
	Shaders: []Shader{
		{Source: "integration-tests/windows-gpu/Shaders/scene.slang", Entry: "vertexMain"},
		{Source: "integration-tests/windows-gpu/Shaders/scene.slang", Entry: "fragmentMain"},
	},
}

// GPUView are the shaders of the GPU view's tests, which other platforms
// compile from the same source.
var GPUView = Set{
	Output: "integration-tests/gpu-view/Support/GPUViewTestSupport/GPUViewShaderContainers.swift",
	Type:   "GPUViewShaderContainers",
	Shaders: []Shader{
		{Source: "integration-tests/gpu-view/Shaders/view.slang", Entry: "fillVertex"},
		{Source: "integration-tests/gpu-view/Shaders/view.slang", Entry: "fillFragment"},
	},
	Include: "sdk/package/Shaders", WindowsOnly: true,
}

const recipe = identity.Module + "/internal/dxil"

// Generate compiles set's shaders into its Swift file.
func Generate(name string, set Set) task.Task {
	var sources []string
	for _, shader := range set.Shaders {
		sources = append(sources, shader.Source)
	}
	if set.Include != "" {
		sources = append(sources, set.Include)
	}
	return task.Task{
		Name: name, Role: role.Linux, Recipe: recipe,
		Needs: []string{slang.Linux}, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			found, err := identity.GitSources(ctx, env.Workspace, sources)
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(slang.Linux, "archive")
			arguments := []string{Compiler.URL, Compiler.SHA256, Profile, set.Output, set.Type, set.Include, fmt.Sprint(set.WindowsOnly)}
			for _, shader := range set.Shaders {
				arguments = append(arguments, shader.Source+"#"+shader.Entry)
			}
			return identity.Inputs{Arguments: arguments, Sources: found, Consumed: map[string]string{"slang": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			bundle, err := env.Fetch(ctx, slang.Linux, "archive")
			if err != nil {
				return nil, err
			}
			tools := filepath.Join(directory, "tools")
			if err := os.Mkdir(tools, 0755); err != nil {
				return nil, err
			}
			if err := sdk.ExtractBundle(bundle, tools, slang.Bundle); err != nil {
				return nil, err
			}
			slangc := filepath.Join(tools, slang.Bundle, "bin", "slangc")
			dxc := filepath.Join(tools, "dxc")
			objects := filepath.Join(directory, "objects")
			if err := os.Mkdir(objects, 0755); err != nil {
				return nil, err
			}
			fetch := name + ".dxc"
			actions := []task.Action{{
				Name: fetch, Class: task.Acquire,
				Func: func(ctx context.Context, _ io.Writer) error {
					fetched, err := acquire.Fetch(ctx, Compiler.URL, Compiler.SHA256)
					if err != nil {
						return err
					}
					defer fetched.Release()
					return archive.Extract(fetched.Path, dxc)
				},
			}}
			var include []string
			if set.Include != "" {
				include = []string{"-I", set.Include}
			}
			for _, shader := range set.Shaders {
				actions = append(actions, task.Action{
					Name: name + "." + shader.Entry, Class: task.Compile, After: []string{fetch},
					Command: process.Command{
						Path: slangc, Dir: env.Workspace,
						Args: append([]string{shader.Source, "-entry", shader.Entry, "-target", "dxil", "-profile", Profile,
							"-dxc-path", filepath.Join(dxc, "lib"), "-o", filepath.Join(objects, shader.Entry+".dxil")}, include...),
					},
				})
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			containers := map[string][]byte{}
			for _, shader := range set.Shaders {
				data, err := os.ReadFile(filepath.Join(objects, shader.Entry+".dxil"))
				if err != nil {
					return nil, err
				}
				containers[shader.Entry] = data
			}
			stage := filepath.Join(directory, "stage")
			destination := filepath.Join(stage, set.Output)
			if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
				return nil, err
			}
			if err := os.WriteFile(destination, []byte(Swift(name, set, containers)), 0644); err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	}
}

// Swift is the file that embeds containers, keyed by entry point. Its first
// line exempts it from the formatter.
func Swift(name string, set Set, containers map[string][]byte) string {
	var out strings.Builder
	fmt.Fprintf(&out, "// Generated by collider generate %s. Do not edit.\n", strings.TrimSuffix(name, ".generate"))
	out.WriteString("//\n// Signed DXIL containers, compiled by Slang and DXC at shader model ")
	out.WriteString(strings.ReplaceAll(strings.TrimPrefix(Profile, "sm_"), "_", ".") + ".\n\n")
	fmt.Fprintf(&out, "%s/// The DXIL containers of the shaders, by entry point.\npackage enum %s {\n", map[bool]string{true: "#if os(Windows)\n"}[set.WindowsOnly], set.Type)
	out.WriteString("    package static let dxil: [String: [UInt8]] = [\n")
	for _, shader := range set.Shaders {
		fmt.Fprintf(&out, "        %q: [", shader.Entry)
		for i, b := range containers[shader.Entry] {
			if i%16 == 0 {
				out.WriteString("\n            ")
			} else {
				out.WriteString(" ")
			}
			fmt.Fprintf(&out, "0x%02x,", b)
		}
		out.WriteString("\n        ],\n")
	}
	out.WriteString("    ]\n}\n")
	if set.WindowsOnly {
		out.WriteString("#endif\n")
	}
	return out.String()
}
