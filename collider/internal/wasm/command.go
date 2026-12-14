// Package wasm cross-compiles portable Swift consumers on Linux.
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

func ReadPins(root string) (pins, error) {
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

// Library compiles a Swift module once for all portable consumers.
func Library(module, path, packageName string, imports []string) task.Task {
	return build("wasm.module."+module, module, path, packageName, imports)
}

// Command links a portable client with its complete static import closure.
func Command(id, source, packageName string, imports []string) task.Task {
	return build("wasm."+id, "", source, packageName, imports)
}

func build(name, module, path, packageName string, imports []string) task.Task {
	outputs := []string{"module", "object"}
	reads := []string{"module"}
	if module == "" {
		outputs = []string{"wasm"}
		if name == "wasm.app" {
			outputs = append(outputs, "runtime")
		}
		reads = append(reads, "object")
	}
	var modules []string
	for _, dep := range imports {
		modules = append(modules, "wasm.module."+dep)
	}
	needs := modules
	if name == "wasm.app" {
		needs = append(needs, Bindings)
	}
	return task.Task{
		Name: name, Role: role.Linux, Group: "tests", Target: Target, Configuration: "release",
		Tools: []string{"swift"}, Needs: needs, Outputs: outputs,
		Recipe: identity.Module + "/internal/wasm",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			p, err := ReadPins(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{}
			for _, dep := range modules {
				for _, slot := range reads {
					digest, err := env.Digest(dep, slot)
					if err != nil {
						return identity.Inputs{}, err
					}
					consumed[dep+":"+slot] = digest
				}
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{path})
			args := append([]string{Target, module, packageName, p.Snapshot, p.WasmSDK.SHA256}, imports...)
			if name == "wasm.app" {
				for _, slot := range []string{"tree", "runtime"} {
					digest, err := env.Digest(Bindings, slot)
					if err != nil {
						return identity.Inputs{}, err
					}
					consumed[Bindings+":"+slot] = digest
				}
			}
			return identity.Inputs{Sources: sources, Arguments: args, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			sdk, err := OpenSDK(ctx, env, dir, packageName)
			if err != nil {
				return nil, err
			}
			defer sdk.Release()
			root, chain, compiler := sdk.Root, sdk.Bin, sdk.Swift
			// Only Nucleus imports portable math as WasmLibc. SDK bindings
			// must still be able to import the target overlay by its real name.
			swift := func(args ...string) process.Command {
				return compiler(append(args, "-module-alias", "WasmLibc=WASILibc")...)
			}
			var objects []string
			for i, dep := range modules {
				for _, slot := range reads {
					file, err := env.Fetch(ctx, dep, slot)
					if err != nil {
						return nil, err
					}
					dest := filepath.Join(dir, imports[i]+".swiftmodule")
					if imports[i] == "NucleusSecureMemoryC" && slot == "module" {
						dest = filepath.Join(dir, imports[i]+".h")
						contents := []byte("module NucleusSecureMemoryC { header \"NucleusSecureMemoryC.h\" export * }\n")
						if err := os.WriteFile(filepath.Join(dir, "module.modulemap"), contents, 0600); err != nil {
							return nil, err
						}
					}
					if slot == "object" {
						dest = filepath.Join(dir, imports[i]+".o")
						objects = append(objects, dest)
					}
					if err := os.Symlink(file, dest); err != nil {
						return nil, err
					}
				}
			}
			execute := func(class string, args []string) error {
				return env.Execute(ctx, []task.Action{
					{Name: name + ".sdk", Class: task.Acquire, Command: process.Command{
						Path: "/usr/bin/tar", Args: []string{"-xzf", sdk.Archive}, Dir: dir, Isolated: true}},
					{Name: name + "." + class, Class: class, After: []string{name + ".sdk"}, Command: swift(args...)},
				})
			}
			if module == "" {
				binary := filepath.Join(dir, strings.TrimPrefix(name, "wasm.")+".wasm")
				args := []string{"-I", dir, path, "-o", binary, "-Xlinker", "--gc-sections",
					"-Xclang-linker", "-resource-dir=" + filepath.Join(root, "swift.xctoolchain/usr/lib/clang")}
				if name == "wasm.frame" || name == "wasm.app" {
					// The host calls back after Swift returns, with the instance live.
					args = append(args, "-parse-as-library", "-Xclang-linker", "-mexec-model=reactor")
				}
				if name == "wasm.app" {
					tree, err := env.Tree(ctx, Bindings)
					if err != nil {
						return nil, err
					}
					runtime, err := env.Fetch(ctx, Bindings, "runtime")
					if err != nil {
						return nil, err
					}
					args = append(args, "-I", tree, "-Xlinker", "--export=__main_argc_argv")
					for _, binding := range []string{"JavaScriptKit", "JavaScriptEventLoop"} {
						args = append(args, "-I", filepath.Join(tree, "_C"+binding), filepath.Join(tree, binding+".o"), filepath.Join(tree, "_C"+binding+".o"))
					}
					return map[string]string{"wasm": binary, "runtime": runtime}, execute(task.Link, append(args, objects...))
				}
				return map[string]string{"wasm": binary}, execute(task.Link, append(args, objects...))
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{path})
			if err != nil {
				return nil, err
			}
			object := filepath.Join(dir, module+".o")
			if module == "NucleusSecureMemoryC" {
				// The volatile wipe requires only the compiler's stddef.h.
				header := filepath.Join(dir, module+".h")
				data, err := os.ReadFile(filepath.Join(path, "include", module+".h"))
				if err != nil {
					return nil, err
				}
				if err := os.WriteFile(header, data, 0600); err != nil {
					return nil, err
				}
				cmd := process.Command{Path: filepath.Join(chain, "clang"), Dir: env.Workspace, Isolated: true,
					Args: []string{"-target", Target, "-ffreestanding", "-O2", "-I", filepath.Join(path, "include"), "-c", filepath.Join(path, module+".c"), "-o", object}}
				return map[string]string{"module": header, "object": object}, env.Execute(ctx, []task.Action{{Name: name + ".compile", Class: task.Compile, Command: cmd}})
			}
			binary := filepath.Join(dir, module+".swiftmodule")
			args := []string{"-I", dir, "-parse-as-library", "-module-name", module, "-whole-module-optimization",
				"-emit-module", "-emit-module-path", binary, "-emit-object", "-o", object}
			for _, s := range sources {
				if strings.HasSuffix(s.Path, ".swift") {
					args = append(args, s.Path)
				}
			}
			return map[string]string{"module": binary, "object": object}, execute(task.Compile, args)
		},
	}
}

const Bindings = "wasm.javascriptkit"

type SDK struct {
	Root, Bin, Archive string
	Release            func()
	Swift              func(...string) process.Command
}

func OpenSDK(ctx context.Context, env *task.Env, dir, packageName string) (*SDK, error) {
	p, err := ReadPins(env.Workspace)
	if err != nil {
		return nil, err
	}
	chain, err := role.FindLinuxToolchain(ctx)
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

	bundle := p.Snapshot + "_wasm"
	root := filepath.Join(dir, bundle+".artifactbundle", bundle, Target)
	compiler := func(args ...string) process.Command {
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

	return &SDK{root, chain.Bin, archive.Path, archive.Release, compiler}, nil
}
