// Package webrender builds the shared drawing and text objects and Swift importer.
package webrender

import (
	"context"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webcompiler"
	"github.com/nucleus-os/nucleus/collider/internal/webframework"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
	"github.com/nucleus-os/nucleus/collider/internal/webskia"
	"github.com/nucleus-os/nucleus/collider/internal/webtools"
)

const (
	Name     = "web.renderer"
	Threaded = "web.threads.renderer"
	Include  = "/work/imports"
	Em       = "/work/install/emscripten/em++"
)

// The directories of the native owners the renderer adapts, as the graph
// declares them. Its applications read the same headers.
func Bridge(m webframework.Modules) string     { return m.Path("SkiaGraphiteBridge") }
func Text(m webframework.Modules) string       { return m.Path("TextBackendNative") }
func TextBridge(m webframework.Modules) string { return m.Path("TextRenderingBridge") }

// GraphiteFlags keeps the application and the worker control on the same
// device bridge, Emdawn port, C++ ABI and set of Skia archives.
func GraphiteFlags(render string) []string {
	flags := []string{
		"--use-port=/port/emdawnwebgpu.port.py", "-std=c++20", "-fwasm-exceptions", "-fno-rtti", "-O2",
		"-I/skia", "-DSK_GRAPHITE", "-DSK_DAWN", "-DSK_FORCE_8_BYTE_ALIGNMENT", "-DSKVX_DISABLE_SIMD",
		"-DSK_DISABLE_TRACING", "-DSK_TRIVIAL_ABI=[[clang::trivial_abi]]", "-DNDEBUG", "-I" + strings.TrimSuffix(render, "/"),
		render + "GraphiteDevice.cpp", "-sMODULARIZE", "-sEXPORT_ES6", "-sALLOW_MEMORY_GROWTH",
		"-sSTACK_SIZE=1048576", "-sEXPORTED_RUNTIME_METHODS=HEAPU8", "--no-entry",
	}
	for _, a := range strings.Fields("skia skcms skshaper skunicode_icu skunicode_core icu harfbuzz freetype2 png zlib") {
		flags = append(flags, "/skia/out/lib"+a+".a")
	}
	return flags
}

// backend is the one file of the text backend the browser adapts.
func backend(m webframework.Modules) string {
	return m.Path("TextBackend") + "/SkiaTextLayoutBackend.swift"
}

func Task(name string, m webframework.Modules) task.Task {
	sdk, skia, frameworks := websdk.Name, webskia.Name, webframework.Frameworks
	if name == Threaded {
		sdk, skia, frameworks = websdk.Threaded, webskia.Threaded, webframework.Threaded
	}
	needs := []string{webcompiler.Name, sdk, skia, frameworks}
	return webtools.Reads(task.Task{Name: name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release", Recipe: identity.Module + "/internal/webrender", Needs: needs, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			in, err := webframework.Inputs(ctx, env, needs, append(m.Headers(), Bridge(m), Text(m), TextBridge(m), backend(m)))
			in.Arguments = append(in.Arguments, websdk.Sources.SHA256)
			return in, err
		}, Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			return build(ctx, env, dir, m, name, sdk, skia, frameworks)
		}})
}

// Expose textual headers so the importer has one owner for each declaration.
// Links are transient and target fixed sandbox mounts.
func HeaderView(dir, sdk string) error {
	// Expose only the Swift annotations. Putting a second Clang resource
	// directory ahead of Emscripten hides its stdint.h definitions.
	if err := os.Mkdir(dir+"/imports", 0755); err != nil {
		return err
	}
	if err := os.Symlink("/sdk/clang/include/swift", dir+"/imports/swift"); err != nil {
		return err
	}
	const sys = webframework.Sysroot + "/include/c++/v1"
	for _, sub := range []string{"", "/emscripten", "/emscripten/wasm32", "/headers"} {
		src, dest, target := sdk+sub, dir+"/resources"+sub, "/sdk"+sub
		if sub == "/headers" {
			// Enumerate the private host cache. Symlinks resolve in the sandbox.
			src, dest, target = dir+"/em-cache/sysroot/include/c++/v1", dir+"/headers", sys
		}
		if err := os.MkdirAll(dest, 0755); err != nil {
			return err
		}
		files, err := os.ReadDir(src)
		if err != nil {
			return err
		}
		for _, f := range files {
			name := f.Name()
			if name == "emscripten" || name == "wasm32" || sub == "/headers" && name == "module.modulemap" {
				continue
			}
			if name == "emscripten-libc.modulemap" {
				data, err := os.ReadFile(src + "/" + name)
				if err != nil {
					return err
				}
				if err = os.WriteFile(dest+"/"+name, []byte(strings.ReplaceAll(string(data), "  header ", "  textual header ")), 0644); err != nil {
					return err
				}
			} else if err := os.Symlink(target+"/"+name, dest+"/"+name); err != nil {
				return err
			}
		}
	}
	return nil
}

func SwiftFlags(renderer string) []string {
	flags := webframework.Flags("/work/resources")
	return append(flags, "-I", "/frameworks", "-load-plugin-library", renderer+"/libSwiftMacros.so",
		"-Xcc", "-nostdinc++", "-Xcc", "-isystem", "-Xcc", "/work/headers", "-Xcc", "-isystem", "-Xcc", webframework.Sysroot+"/include/compat")
}

func plugin(w *webtools.Workspace) error {
	d, out := w.Dir, w.Dir
	var edits adaptation
	host := "/work/" + webcompiler.Compiler + "/usr/lib/swift/host"
	files, e := filepath.Glob(d + "/swift-" + websdk.Development + "/lib/Macros/Sources/SwiftMacros/*.swift")
	if e != nil {
		return e
	}
	for i, file := range files {
		if filepath.Base(file) == "SwiftifyImportMacro.swift" {
			data, e := os.ReadFile(file)
			if e != nil {
				return e
			}
			files[i] = out + "/SwiftifyImportMacro.swift"
			if e := os.WriteFile(files[i], []byte(edits.replace(string(data), `"std.__1.",`, `"std.__1.", "std.__2.",`)), 0644); e != nil {
				return e
			}
		}
	}
	if edits.err != nil {
		return edits.err
	}
	for i, file := range files {
		files[i] = "/work" + strings.TrimPrefix(file, d)
	}
	// Collider always compiles the complete plugin. Incremental LLVM
	// would vary .swift_modhash and the ELF build ID across clean builds.
	return w.Run(task.Compile, "/work/render", webframework.Compiler, append([]string{"-emit-library", "-Xfrontend", "-disable-incremental-llvm-codegen", "-module-name", "SwiftMacros", "-I", host, "-L",
		host, "-Xlinker", "-rpath", "-Xlinker", host, "-o", "libSwiftMacros.so"}, files...)...)
}

func build(ctx context.Context, env *task.Env, dir string, m webframework.Modules, name, runtimeSDK, skia, frameworks string) (map[string]string, error) {
	w, err := webtools.Open(ctx, env, dir, name, websdk.Sources)
	if err != nil {
		return nil, err
	}
	defer w.Close()
	defer os.RemoveAll(filepath.Join(dir, "swift-"+websdk.Development))
	for dep, path := range map[string]string{webcompiler.Name: webcompiler.Mount, runtimeSDK: "/sdk", skia: "/skia", frameworks: "/frameworks"} {
		if err = w.Mount(dep, path); err != nil {
			return nil, err
		}
	}
	sdk, err := env.Tree(ctx, runtimeSDK)
	if err != nil {
		return nil, err
	}
	if err = HeaderView(dir, sdk); err != nil {
		return nil, err
	}
	out := dir + "/render"
	if err = os.MkdirAll(out+"/include/SkiaGraphite", 0755); err != nil {
		return nil, err
	}
	if err = Font(env.Workspace+"/"+Text(m), dir, "/font.ttf"); err != nil {
		return nil, err
	}
	text := "/repo/" + Text(m)
	tb := "/repo/" + TextBridge(m)
	bridge := "/repo/" + Bridge(m)
	const cwd = "/work/render"
	flags := []string{"-c", "-O2", "-std=c++20", "-fwasm-exceptions", "-I" + Include, "-I/skia", "-DSK_GRAPHITE", "-DSK_DAWN", "-DSK_FORCE_8_BYTE_ALIGNMENT", "-DSKVX_DISABLE_SIMD", "-DSK_DISABLE_TRACING", "-DSK_TRIVIAL_ABI=[[clang::trivial_abi]]", "-DNDEBUG"}
	if name == Threaded {
		flags = append(flags, "-pthread")
	}
	if err = w.Run(task.Compile, cwd, Em, append(flags, "-fno-rtti", "-I"+bridge+"/include", bridge+"/Drawing.cpp")...); err != nil {
		return nil, err
	}
	if err = w.Run(task.Compile, cwd, Em, append(flags, "-fno-rtti", "-I"+text+"/include", "-I"+tb+"/include", "-I/skia/third_party/externals/icu/source/common", "/work/TextRegistry.cpp", text+"/skia_text_backend.cpp", tb+"/TextRenderingBridge.cpp")...); err != nil {
		return nil, err
	}
	if err = plugin(w); err != nil {
		return nil, err
	}
	if err = textBackend(env.Workspace, out, m); err != nil {
		return nil, err
	}
	const header = "/include/SkiaGraphite/Graphite.hpp"
	const module = "/include/SkiaGraphiteBridge.modulemap"
	source := env.Workspace + "/" + Bridge(m)
	data, err := os.ReadFile(source + header)
	if err != nil {
		return nil, err
	}
	if err = os.WriteFile(out+header, []byte(strings.ReplaceAll(string(data), "SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED", "SWIFT_SELF_CONTAINED")), 0644); err != nil {
		return nil, err
	}
	mapping, err := os.ReadFile(source + module)
	if err != nil {
		return nil, err
	}
	if err = os.WriteFile(out+module, mapping, 0644); err != nil {
		return nil, err
	}
	var edits adaptation
	ui := edits.replace(string(mapping), "    export *", "    header \"../TextLayoutBuilder.hpp\"\n    export *")
	if edits.err != nil {
		return nil, edits.err
	}
	if err = os.WriteFile(out+"/include/UI.modulemap", []byte(ui), 0644); err != nil {
		return nil, err
	}
	args := append(SwiftFlags(cwd), m.UIImports("/repo", "/frameworks")...)
	if name == Threaded {
		args = append(args, webframework.PthreadFlags()...)
	}
	args = append(args, "-Xcc", "-fmodule-map-file="+cwd+"/Text.modulemap", "-module-name", "TextBackend", "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20", "-Xcc", "-I"+Include, "-Xcc", "-fmodule-map-file="+cwd+"/include/UI.modulemap", "-emit-module", "-emit-module-path", "TextBackend.swiftmodule", "SkiaTextLayoutBackend.swift", "-o", "TextBackend.o")
	if err = w.Run(task.Compile, cwd, webframework.Compiler, args...); err != nil {
		return nil, err
	}
	tree := dir + "/render.tar"
	return map[string]string{"tree": tree}, archive.Write(out, tree)
}
