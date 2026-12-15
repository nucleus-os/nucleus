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
	Name       = "web.renderer"
	Bridge     = "core/swift/Sources/NucleusSkiaGraphite/cxx"
	Text       = "core/render-cxx/skia"
	TextBridge = "core/swift/Sources/NucleusTextRenderingBridge"
	Include    = "/work/imports"
	Em         = "/work/install/emscripten/em++"
)

func Task(secure string) task.Task {
	needs := []string{webcompiler.Name, websdk.Name, webskia.Name, webframework.Frameworks}
	return task.Task{Name: Name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release", Recipe: identity.Module + "/internal/webrender", Needs: needs, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			in, err := webframework.Inputs(ctx, env, needs, []string{Bridge, Text, TextBridge, webframework.Trace + "/include", secure + "/include", "core/swift/Sources/NucleusTextBackend/SkiaTextLayoutBackend.swift"})
			in.Arguments = append(in.Arguments, websdk.Sources.SHA256)
			return in, err
		}, Run: build}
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
			src, dest, target = dir+strings.TrimPrefix(sys, "/work"), dir+"/headers", sys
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
	host := "/work/" + websdk.Compiler + "/usr/lib/swift/host"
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
	return w.Run(task.Compile, "/work/render", webframework.Compiler, append([]string{"-emit-library", "-module-name", "SwiftMacros", "-I", host, "-L",
		host, "-Xlinker", "-rpath", "-Xlinker", host, "-o", "libSwiftMacros.so"}, files...)...)
}

func build(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	w, err := webtools.Open(ctx, env, dir, Name, websdk.Sources)
	if err != nil {
		return nil, err
	}
	for dep, path := range map[string]string{webcompiler.Name: webcompiler.Mount, websdk.Name: "/sdk", webskia.Name: "/skia", webframework.Frameworks: "/frameworks"} {
		if err = w.Mount(dep, path); err != nil {
			return nil, err
		}
	}
	sdk, err := env.Tree(ctx, websdk.Name)
	if err != nil {
		return nil, err
	}
	if err = HeaderView(dir, sdk); err != nil {
		return nil, err
	}
	out := dir + "/render"
	if err = os.MkdirAll(out+"/include/NucleusSkiaGraphite", 0755); err != nil {
		return nil, err
	}
	if err = Font(env.Workspace+"/"+Text, dir, "/font.ttf"); err != nil {
		return nil, err
	}
	const text = "/repo/" + Text
	const tb = "/repo/" + TextBridge
	const bridge = "/repo/" + Bridge
	const cwd = "/work/render"
	flags := []string{"-c", "-O2", "-std=c++20", "-fwasm-exceptions", "-I" + Include, "-I/skia", "-DSK_GRAPHITE", "-DSK_DAWN", "-DSK_FORCE_8_BYTE_ALIGNMENT", "-DSKVX_DISABLE_SIMD", "-DSK_DISABLE_TRACING", "-DSK_TRIVIAL_ABI=[[clang::trivial_abi]]", "-DNDEBUG"}
	if err = w.Run(task.Compile, cwd, Em, append(flags, "-I"+bridge+"/include", bridge+"/Drawing.cpp")...); err != nil {
		return nil, err
	}
	if err = w.Run(task.Compile, cwd, Em, append(flags, "-fno-rtti", "-I"+text+"/include", "-I"+tb+"/include", "-I/skia/third_party/externals/icu/source/common", "/work/TextRegistry.cpp", text+"/skia_text_backend.cpp", tb+"/TextRenderingBridge.cpp")...); err != nil {
		return nil, err
	}
	if err = plugin(w); err != nil {
		return nil, err
	}
	if err = textBackend(env.Workspace, out); err != nil {
		return nil, err
	}
	const header = "/include/NucleusSkiaGraphite/Graphite.hpp"
	const module = "/include/NucleusSkiaGraphiteBridge.modulemap"
	source := env.Workspace + "/" + Bridge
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
	args := append(SwiftFlags(cwd), webframework.UIImports("/repo", "/frameworks")...)
	args = append(args, "-Xcc", "-fmodule-map-file="+cwd+"/Text.modulemap", "-module-name", "NucleusTextBackend", "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20", "-Xcc", "-I"+Include, "-Xcc", "-fmodule-map-file="+cwd+"/include/UI.modulemap", "-emit-module", "-emit-module-path", "NucleusTextBackend.swiftmodule", "SkiaTextLayoutBackend.swift", "-o", "NucleusTextBackend.o")
	if err = w.Run(task.Compile, cwd, webframework.Compiler, args...); err != nil {
		return nil, err
	}
	tree := dir + "/render.tar"
	return map[string]string{"tree": tree}, archive.Write(out, tree)
}
