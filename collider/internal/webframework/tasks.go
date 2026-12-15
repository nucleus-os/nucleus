package webframework

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webcompiler"
	"github.com/nucleus-os/nucleus/collider/internal/webkitbindings"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
	"github.com/nucleus-os/nucleus/collider/internal/webtools"
)

const (
	Frameworks = "web.frameworks"
	Host       = "web.host"
	Compiler   = "/work/" + websdk.Compiler + "/usr/bin/swiftc"
	Sysroot    = "/work/install/emscripten/cache/sysroot"
	effect     = "platforms/web/trial/EffectRecording.swift"
)

func Flags(resources string) []string {
	return []string{"-target", "wasm32-unknown-emscripten", "-resource-dir", resources, "-sdk", Sysroot, "-Xfrontend", "-internalize-at-link", "-swift-version", "6", "-parse-as-library", "-package-name", "Nucleus", "-whole-module-optimization", "-O", "-module-alias", "WasmLibc=EmscriptenLibc", "-emit-object", "-avoid-emit-module-source-info"}
}

// Trace is the directory of the trace bridge, whose headers the UI imports
// and whose two portable units the browser compiles.
func (m Modules) Trace() string { return m.Path("TracyBridge") }

func (m Modules) UIImports(root, dir string) []string {
	return []string{"-Xcc", "-fmodule-map-file=" + root + "/" + m.Trace() + "/include/TracyBridge.modulemap", "-Xcc", "-fmodule-map-file=" + dir + "/Secure.modulemap"}
}
func KitImports() []string {
	return []string{"-I", "/kit", "-I", "/kit/_CJavaScriptKit", "-I", "/kit/_CJavaScriptEventLoop"}
}

func Inputs(ctx context.Context, env *task.Env, needs, paths []string) (identity.Inputs, error) {
	args, err := webtools.Versions(ctx)
	if err != nil {
		return identity.Inputs{}, err
	}
	in := identity.Inputs{Arguments: args, Consumed: map[string]string{}}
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

func (m Modules) Task(name string) task.Task {
	needs := []string{webcompiler.Name, websdk.Name}
	names := slices.Concat(m.Frame, []string{"Tracy"}, m.UI, []string{"NucleusUI"}, m.App, []string{"Nucleus"})
	secure, trace := m.Path("SecureMemoryC"), m.Trace()
	paths := []string{secure, trace, effect}
	if name == Host {
		needs = append(needs, Frameworks, webkitbindings.Name)
		names = []string{"WebHost"}
		paths = []string{secure + "/include", trace + "/include"}
	}
	sources := func(root, n string) ([]string, error) {
		switch n {
		case "Tracy":
			return []string{root + "/" + m.Path(n) + "/Trace.swift"}, nil
		case "Nucleus":
			return []string{root + "/" + m.Path(n) + "/Nucleus.swift"}, nil
		}
		return m.Sources(root, n)
	}
	return task.Task{Name: name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release", Needs: needs, Outputs: []string{"tree"}, Recipe: identity.Module + "/internal/webframework",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			files := slices.Clone(paths)
			var args []string
			for _, n := range names {
				list, err := sources(env.Workspace, n)
				if err != nil {
					return identity.Inputs{}, err
				}
				for _, file := range list {
					files = append(files, strings.TrimPrefix(file, env.Workspace+"/"))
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
			if err = w.Mount(webcompiler.Name, webcompiler.Mount); err != nil {
				return nil, err
			}
			if err = w.Mount(websdk.Name, "/sdk"); err != nil {
				return nil, err
			}
			out := dir + "/modules"
			if err = os.Mkdir(out, 0755); err != nil {
				return nil, err
			}
			flags := Flags("/sdk")
			if name == Host {
				if err = w.Mount(Frameworks, "/frameworks"); err != nil {
					return nil, err
				}
				if err = w.Mount(webkitbindings.Name, "/kit"); err != nil {
					return nil, err
				}
				flags = append(flags, KitImports()...)
				flags = append(flags, "-I", "/frameworks")
				flags = append(flags, m.UIImports("/repo", "/frameworks")...)
			} else {
				if err = compileBridges(w, secure, trace); err != nil {
					return nil, err
				}
				flags = append(flags, "-I", "/work/modules")
				flags = append(flags, m.UIImports("/repo", "/work/modules")...)
			}
			for _, n := range names {
				files, err := sources(env.Workspace, n)
				if err != nil {
					return nil, err
				}
				for i, path := range files {
					files[i] = "/repo" + strings.TrimPrefix(path, env.Workspace)
				}
				if n == "NucleusUI" {
					files, err = adaptUI(w, files)
					if err != nil {
						return nil, err
					}
				}
				args := slices.Concat(flags, m.Arguments(n), files)
				if err = w.Run(task.Compile, "/work/modules", Compiler, args...); err != nil {
					return nil, fmt.Errorf("%s: %w", n, err)
				}
			}
			tree := dir + "/modules.tar"
			return map[string]string{"tree": tree}, archive.Write(out, tree)
		}}
}

func compileBridges(w *webtools.Workspace, secure, trace string) error {
	secure, trace = "/repo/"+secure, "/repo/"+trace
	module := "module SecureMemoryC { header \"" + secure + "/include/SecureMemoryC.h\" export * }"
	if err := os.WriteFile(w.Dir+"/modules/Secure.modulemap", []byte(module), 0644); err != nil {
		return err
	}
	const em = "/work/install/emscripten/"
	if err := w.Run(task.Compile, "/work/modules", em+"emcc", "-O2", "-I"+secure+"/include", "-c", secure+"/SecureMemoryC.c", "-o", "Secure.o"); err != nil {
		return err
	}
	return w.Run(task.Compile, "/work/modules", em+"em++", "-std=c++20", "-O2", "-I"+trace+"/include", "-c", trace+"/TraceBridge.cpp", trace+"/SystemTraceMarkers.cpp")
}

// EffectContext gives the browser and native reference the same trial
// extension in the file that owns the private recording state.
func EffectContext(root, source, destination string) error {
	data, err := os.ReadFile(source)
	if err != nil {
		return err
	}
	extra, err := os.ReadFile(filepath.Join(root, effect))
	if err != nil {
		return err
	}
	return os.WriteFile(destination, append(data, extra...), 0644)
}

// The current SDK lacks Observation. Omit it only in the browser copy.
func adaptUI(w *webtools.Workspace, files []string) ([]string, error) {
	omit := regexp.MustCompile(`(?m)^.*(ownedObservationTokens|cancelOwnedObservations\(\)).*\n`)
	var inputs []string
	for _, file := range files {
		name := filepath.Base(file)
		if name == "RetainedObservation.swift" {
			continue
		}
		source := w.Root + strings.TrimPrefix(file, "/repo")
		if name == "GraphicsContext.swift" {
			if err := EffectContext(w.Root, source, w.Dir+"/"+name); err != nil {
				return nil, err
			}
			inputs = append(inputs, "/work/"+name)
			continue
		}
		data, err := os.ReadFile(source)
		if err != nil {
			return nil, err
		}
		if !omit.Match(data) {
			inputs = append(inputs, file)
			continue
		}
		if err = os.WriteFile(w.Dir+"/"+name, omit.ReplaceAll(data, nil), 0644); err != nil {
			return nil, err
		}
		inputs = append(inputs, "/work/"+name)
	}
	return inputs, nil
}
