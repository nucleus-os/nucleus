// Package wasm cross-compiles portable Swift consumers on Linux.
package wasm

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const Target = "wasm32-unknown-wasip1"

type pins struct {
	Snapshot string
	WasmSDK  struct{ URL, SHA256 string }
}

func ReadPins(root string) (pins, error) {
	var p pins
	data, err := os.ReadFile(filepath.Join(root, role.ToolchainInputs))
	if err == nil {
		err = json.Unmarshal(data, &p)
	}
	if err != nil {
		return p, err
	}
	if p.Snapshot == "" || p.WasmSDK.URL == "" || len(p.WasmSDK.SHA256) != 64 {
		return p, fmt.Errorf("pin the Swift release and Wasm SDK URL and SHA-256 in %s", role.ToolchainInputs)
	}
	return p, nil
}

// CLibrary reports a module the portable build compiles as freestanding C.
// Each has one source and one header and reads nothing beyond stddef.h.
func CLibrary(module string) bool {
	return module == "SecureMemoryC" || module == "ObjectLivenessC"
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
	return Reads(task.Task{
		Name: name, Role: role.Linux, Group: "tests", Target: Target, Configuration: "release",
		Needs: needs, Outputs: outputs,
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
			root, compiler := sdk.Root, sdk.Swift
			// Only Bitmeadow imports portable math as WasmLibc. SDK bindings
			// must still be able to import the target overlay by its real name.
			swift := func(args ...string) process.Command {
				return compiler(append(args, "-module-alias", "WasmLibc=WASILibc")...)
			}
			var objects []string
			var moduleMap strings.Builder
			for i, dep := range modules {
				for _, slot := range reads {
					file, err := env.Fetch(ctx, dep, slot)
					if err != nil {
						return nil, err
					}
					dest := filepath.Join(dir, imports[i]+".swiftmodule")
					if CLibrary(imports[i]) && slot == "module" {
						dest = filepath.Join(dir, imports[i]+".h")
						fmt.Fprintf(&moduleMap, "module %[1]s { header \"%[1]s.h\" export * }\n", imports[i])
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
			if moduleMap.Len() != 0 {
				if err := os.WriteFile(filepath.Join(dir, "module.modulemap"), []byte(moduleMap.String()), 0600); err != nil {
					return nil, err
				}
			}
			execute := func(class string, args []string) error {
				return env.Execute(ctx, []task.Action{
					{Name: name + "." + class, Class: class, Command: swift(args...)},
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
			if CLibrary(module) {
				header := filepath.Join(dir, module+".h")
				data, err := os.ReadFile(filepath.Join(path, "include", module+".h"))
				if err != nil {
					return nil, err
				}
				if err := os.WriteFile(header, data, 0600); err != nil {
					return nil, err
				}
				cmd := sdk.Run(env.Workspace, Clang,
					"-target", Target, "-ffreestanding", "-O2", "-I", filepath.Join(path, "include"), "-c", filepath.Join(path, module+".c"), "-o", object)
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
	})
}

const Bindings = "wasm.javascriptkit"

// Clang is the Swift toolchain's Clang in an SDK's root.
const Clang = linuxroot.SwiftBin + "/clang"

// Reads gives a task that compiles with the SDK its environment: the Swift
// toolchain the SDK was published with, over the runtime alone. The SDK
// supplies the target's headers and libraries.
func Reads(t task.Task) task.Task { return linuxroot.Cross.Reads(t) }

// SDK leases one immutable WASI bundle for the task's sandbox.
type SDK struct {
	// Root is the target's path inside the sandbox.
	Root    string
	Release func()
	// Tools is the root of every command: the checkout and the bundle
	// read-only, the task's directory writable. A recipe adds what else
	// its commands read.
	Tools *process.Root
	Swift func(...string) process.Command

	directory string
}

// Run is a command of the SDK's root in directory. Its home is the task's
// directory, so the task's compiles share one module cache.
func (sdk *SDK) Run(directory, path string, args ...string) process.Command {
	return process.Command{Path: path, Args: args, Dir: directory, Isolated: true, Root: sdk.Tools,
		Env: []string{"PATH=" + linuxroot.SwiftBin + ":/usr/bin", "HOME=" + sdk.directory}}
}

// Unpack extracts a gzipped archive the root shows into the task's
// directory.
func (sdk *SDK) Unpack(archive string, members ...string) process.Command {
	return sdk.Run(sdk.directory, "/usr/bin/tar", append([]string{"-xzf", archive}, members...)...)
}

// OpenSDK mounts the pinned SDK read-only at the original task-local
// path. Only the installation action writes the shared tree. The Swift toolchain's tree is the release the SDK names: one
// file pins both.
func OpenSDK(ctx context.Context, env *task.Env, dir, packageName string) (*SDK, error) {
	p, err := ReadPins(env.Workspace)
	if err != nil {
		return nil, err
	}
	tools, err := linuxroot.Cross.Root(ctx, env)
	if err != nil {
		return nil, err
	}
	store, err := cache.Open("environments")
	if err != nil {
		return nil, err
	}
	bundle := p.Snapshot + "_wasm"
	artifact := bundle + ".artifactbundle"
	target := filepath.Join(artifact, bundle, Target)
	lease, err := store.Use(ctx, "wasi-"+p.WasmSDK.SHA256, func(path string) bool {
		info, err := os.Stat(filepath.Join(path, target, "WASI.sdk"))
		return err == nil && info.IsDir()
	}, func(stage string) error {
		archive, err := acquire.Fetch(ctx, p.WasmSDK.URL, p.WasmSDK.SHA256)
		if err != nil {
			return err
		}
		defer archive.Release()
		if err := os.Mkdir(stage, 0700); err != nil {
			return err
		}
		command := process.Command{Path: "/usr/bin/tar", Args: []string{"-xzf", "/archive"}, Dir: "/stage", Env: []string{"PATH=/usr/bin"}, Isolated: true,
			Root: tools.With(process.Bind{Source: archive.Path, Target: "/archive"}, process.Bind{Source: stage, Target: "/stage", Writable: true})}
		return env.Execute(ctx, []task.Action{{Name: filepath.Base(dir) + ".sdk", Class: task.Acquire, Command: command}})
	})
	if err != nil {
		return nil, fmt.Errorf("prepare Swift Wasm SDK: %w", err)
	}
	tools.Read(env.Workspace).Write(dir)
	tools = tools.With(process.Bind{Source: filepath.Join(lease.Path, artifact), Target: filepath.Join(dir, artifact)})
	root := filepath.Join(dir, target)
	sdk := &SDK{Root: root, Release: lease.Release, Tools: tools, directory: dir}
	sdk.Swift = func(args ...string) process.Command {
		// Each build starts clean. The incremental LLVM hash embeds
		// transient paths in the linked command's data section.
		flags := []string{"-target", Target, "-swift-version", "6", "-O", "-static-stdlib",
			"-Xfrontend", "-disable-incremental-llvm-codegen",
			"-sdk", filepath.Join(root, "WASI.sdk"),
			"-resource-dir", filepath.Join(root, "swift.xctoolchain/usr/lib/swift_static")}
		if packageName != "" {
			flags = append(flags, "-package-name", packageName)
		}
		return sdk.Run(env.Workspace, linuxroot.SwiftBin+"/swiftc", append(flags, args...)...)
	}
	return sdk, nil
}
