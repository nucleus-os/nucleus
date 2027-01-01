package webframework

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webcompiler"
	"github.com/nucleus-os/nucleus/collider/internal/webkitbindings"
	"github.com/nucleus-os/nucleus/collider/internal/webport"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
	"github.com/nucleus-os/nucleus/collider/internal/webtools"
)

const (
	Frameworks = "web.frameworks"
	Host       = "web.host"
	Threaded   = "web.threads.frameworks"
	WorkerHost = "web.threads.host"
	Compiler   = "/work/" + webcompiler.Compiler + "/usr/bin/swiftc"
	Sysroot    = "/work/install/emscripten/cache/sysroot"
)

func Flags(resources string) []string {
	return []string{"-target", "wasm32-unknown-emscripten", "-resource-dir", resources, "-sdk", Sysroot, "-Xfrontend", "-internalize-at-link", "-swift-version", "6", "-parse-as-library", "-package-name", "Nucleus", "-whole-module-optimization", "-O", "-module-alias", "WasmLibc=EmscriptenLibc", "-emit-object", "-avoid-emit-module-source-info"}
}

// Trace is the directory of the trace bridge, whose headers the UI imports
// and whose two portable units the browser compiles.
// webGPUHeader is where every browser sandbox finds the port's C interface.
const webGPUHeader = "/port/webgpu/include/webgpu/webgpu.h"

func (m Modules) Trace() string { return m.Path("TracyBridge") }

func (m Modules) UIImports(root, dir string) []string {
	return []string{"-Xcc", "-fmodule-map-file=" + root + "/" + m.Trace() + "/include/TracyBridge.modulemap", "-Xcc", "-fmodule-map-file=" + dir + "/C.modulemap"}
}
func KitImports() []string {
	return []string{"-I", "/kit", "-I", "/kit/_CJavaScriptKit", "-I", "/kit/_CJavaScriptEventLoop"}
}

func Inputs(ctx context.Context, env *task.Env, needs, paths []string) (identity.Inputs, error) {
	var err error
	in := identity.Inputs{Arguments: []string{webcompiler.Emscripten.SHA256}, Consumed: map[string]string{}}
	for _, dep := range needs {
		digest, err := env.Digest(dep, "tree")
		if err != nil {
			return in, err
		}
		in.Consumed[dep+":tree"] = digest
	}
	in.Sources, err = identity.GitSources(ctx, env.Workspace, paths)
	return in, err
}

// PthreadFlags selects the lock implementation and the matching Clang ABI.
func PthreadFlags() []string {
	return []string{"-D", "NUCLEUS_WASM_PTHREADS", "-Xcc", "-pthread", "-Xcc", "-matomics", "-Xcc", "-mbulk-memory"}
}

func (m Modules) Task(name string) task.Task {
	sdk, frameworks, kit := websdk.Name, Frameworks, webkitbindings.Name
	threaded := name == Threaded || name == WorkerHost
	if threaded {
		sdk, frameworks, kit = websdk.Threaded, Threaded, webkitbindings.Threaded
	}
	needs := []string{webcompiler.Name, sdk}
	names := slices.Concat(m.Frame, m.UI, []string{"NucleusUI"}, m.App, []string{"Nucleus"}, m.GPU)
	needs = append(needs, webport.Name)
	secure, trace := m.Path("SecureMemoryC"), m.Trace()
	paths := append(m.Headers(), secure, trace)
	host := name == Host || name == WorkerHost
	if host {
		needs = append(needs, frameworks, kit)
		names = []string{"WebHost"}
		paths = m.Headers()
	}
	sources := func(root, n string) ([]string, error) {
		if n == "Nucleus" {
			return []string{root + "/" + m.Path(n) + "/Nucleus.swift"}, nil
		}
		return m.Sources(root, n)
	}
	return webtools.Reads(task.Task{Name: name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release", Needs: needs, Outputs: []string{"tree"}, Recipe: identity.Module + "/internal/webframework",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			files := slices.Clone(paths)
			var args []string
			for _, n := range names {
				list, err := sources(env.Workspace, n)
				if err != nil {
					return identity.Inputs{}, err
				}
				for _, file := range list {
					rel, err := filepath.Rel(env.Workspace, file)
					if err != nil {
						return identity.Inputs{}, err
					}
					files = append(files, filepath.ToSlash(rel))
				}
				args = append(args, m.Arguments(n)...)
			}
			in, err := Inputs(ctx, env, needs, files)
			in.Arguments = append(in.Arguments, args...)
			return in, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			w, err := webtools.Open(ctx, env, dir, name)
			if err != nil {
				return nil, err
			}
			defer w.Close()
			if err = w.Mount(webcompiler.Name, webcompiler.Mount); err != nil {
				return nil, err
			}
			if err = w.Mount(sdk, "/sdk"); err != nil {
				return nil, err
			}
			if err = w.Mount(webport.Name, "/port"); err != nil {
				return nil, err
			}
			out := dir + "/modules"
			if err = os.Mkdir(out, 0755); err != nil {
				return nil, err
			}
			flags := Flags("/sdk")
			if threaded {
				flags = append(flags, PthreadFlags()...)
			}
			if host {
				if err = w.Mount(frameworks, "/frameworks"); err != nil {
					return nil, err
				}
				if err = w.Mount(kit, "/kit"); err != nil {
					return nil, err
				}
				flags = append(flags, KitImports()...)
				flags = append(flags, "-I", "/frameworks")
				flags = append(flags, m.UIImports("/repo", "/frameworks")...)
			} else {
				if err = m.compileBridges(w, threaded); err != nil {
					return nil, err
				}
				flags = append(flags, "-I", "/work/modules")
				flags = append(flags, m.UIImports("/repo", "/work/modules")...)
			}
			var steps []webtools.Step
			for _, n := range names {
				files, err := sources(env.Workspace, n)
				if err != nil {
					return nil, err
				}
				for i, path := range files {
					files[i] = "/repo" + strings.TrimPrefix(path, env.Workspace)
				}
				steps = append(steps, webtools.Step{Name: n, After: m.Before(n, names), Args: slices.Concat(flags, m.Arguments(n), files)})
			}
			if err = w.RunAll(task.Compile, "/work/modules", Compiler, steps); err != nil {
				return nil, err
			}
			tree := dir + "/modules.tar"
			return map[string]string{"tree": tree}, archive.Write(out, tree)
		}})
}

func (m Modules) compileBridges(w *webtools.Workspace, threaded bool) error {
	secure, trace := "/repo/"+m.Path("SecureMemoryC"), "/repo/"+m.Trace()
	var moduleMap strings.Builder
	for _, name := range cModules {
		fmt.Fprintf(&moduleMap, "module %[1]s { header \"/repo/%[2]s/include/%[1]s.h\" export * }\n", name, m.Path(name))
	}
	fmt.Fprintf(&moduleMap, "module WebGPUC { header \"%s\" export * }\n", webGPUHeader)
	if err := os.WriteFile(w.Dir+"/modules/C.modulemap", []byte(moduleMap.String()), 0644); err != nil {
		return err
	}
	const em = "/work/install/emscripten/"
	flags := []string{"-O2", "-c"}
	if threaded {
		flags = append(flags, "-pthread")
	}
	if err := w.Run(task.Compile, "/work/modules", em+"emcc", append(flags, "-I"+secure+"/include", secure+"/SecureMemoryC.c", "-o", "Secure.o")...); err != nil {
		return err
	}
	return w.Run(task.Compile, "/work/modules", em+"em++", append(flags, "-std=c++20", "-I"+trace+"/include", trace+"/TraceBridge.cpp", trace+"/SystemTraceMarkers.cpp")...)
}
