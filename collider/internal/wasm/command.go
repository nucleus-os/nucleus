// Package wasm cross-compiles standalone Swift consumers on Linux.
package wasm

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const Target = "wasm32-unknown-wasip1"

type pins struct {
	Snapshot string
	WasmSDK  struct{ URL, SHA256 string }
}

func readPins(root string) (pins, error) {
	var p pins
	data, err := os.ReadFile(filepath.Join(root, "swift-sdk/toolchain-inputs.json"))
	if err == nil {
		err = json.Unmarshal(data, &p)
	}
	if err != nil {
		return p, err
	}
	if p.Snapshot == "" || p.WasmSDK.URL == "" || len(p.WasmSDK.SHA256) != 64 {
		return p, fmt.Errorf("pin the Swift release and Wasm SDK URL and SHA-256 in swift-sdk/toolchain-inputs.json")
	}
	return p, nil
}

// Command builds a single dependency-free Swift module and its consumer.
// Only first-party fixtures share a package with their module.
func Command(id, framework, path, source, packageName string) task.Task {
	name := "wasm." + id
	return task.Task{
		Name: name, Role: role.Linux, Group: "tests", Target: Target, Configuration: "release",
		Tools: []string{"swift"}, Outputs: []string{"wasm"},
		Recipe: identity.Module + "/internal/wasm",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			p, err := readPins(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{path, source})
			return identity.Inputs{Sources: sources, Arguments: []string{Target, framework, packageName, p.Snapshot, p.WasmSDK.SHA256}}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			p, err := readPins(env.Workspace)
			if err != nil {
				return nil, err
			}
			chain, err := role.FindLinuxToolchain(ctx)
			if err != nil {
				return nil, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{path})
			if err != nil {
				return nil, err
			}
			if chain.Release != p.Snapshot {
				return nil, fmt.Errorf("Wasm SDK requires %s, found %s", p.Snapshot, chain.Release)
			}
			archive, err := acquire.Fetch(ctx, p.WasmSDK.URL, p.WasmSDK.SHA256)
			if err != nil {
				return nil, fmt.Errorf("acquire Swift Wasm SDK: %w", err)
			}
			defer archive.Release()
			bundle := p.Snapshot + "_wasm"
			root := filepath.Join(dir, bundle+".artifactbundle", bundle, Target)
			swift := func(args ...string) process.Command {
				// Each build starts clean. The incremental LLVM hash embeds
				// transient paths in the linked command's data section.
				flags := []string{"-target", Target, "-swift-version", "6", "-O", "-static-stdlib",
					"-Xfrontend", "-disable-incremental-llvm-codegen",
					"-sdk", filepath.Join(root, "WASI.sdk"),
					"-resource-dir", filepath.Join(root, "swift.xctoolchain/usr/lib/swift_static")}
				if packageName != "" {
					flags = append(flags, "-package-name", packageName)
				}
				return process.Command{Path: filepath.Join(chain.Bin, "swiftc"), Args: append(flags, args...),
					Dir: env.Workspace, Env: []string{"PATH=" + chain.Bin + ":/usr/bin:/bin", "HOME=" + dir}, Isolated: true}
			}
			object := filepath.Join(dir, framework+".o")
			module := []string{"-parse-as-library", "-module-name", framework, "-whole-module-optimization",
				"-emit-module", "-emit-module-path", filepath.Join(dir, framework+".swiftmodule"), "-emit-object", "-o", object}
			for _, s := range sources {
				if strings.HasSuffix(s.Path, ".swift") {
					module = append(module, s.Path)
				}
			}
			binary := filepath.Join(dir, id+".wasm")
			err = env.Execute(ctx, []task.Action{
				{Name: name + ".sdk", Class: task.Acquire, Command: process.Command{
					Path: "/usr/bin/tar", Args: []string{"-xzf", archive.Path}, Dir: dir, Isolated: true}},
				{Name: name + ".module", Class: task.Compile, After: []string{name + ".sdk"}, Command: swift(module...)},
				{Name: name + ".link", Class: task.Link, After: []string{name + ".module"},
					Command: swift("-I", dir, source, object, "-o", binary,
						"-Xlinker", "--gc-sections", "-Xclang-linker", "-resource-dir="+filepath.Join(root, "swift.xctoolchain/usr/lib/clang"))},
			})
			return map[string]string{"wasm": binary}, err
		},
	}
}
