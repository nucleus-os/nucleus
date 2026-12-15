package webtrial

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/websdk"
)

func headerView(must func(error), d, lib, cpp, platform string) {
	for _, sub := range []string{"", "/" + platform, "/" + platform + "/wasm32"} {
		must(os.MkdirAll(d+"/resources"+sub, 0755))
		files, e := os.ReadDir(lib + sub)
		must(e)
		for _, file := range files {
			name := file.Name()
			if name == platform || name == "wasm32" {
				continue
			}
			dest := d + "/resources" + sub + "/" + name
			if name == platform+"-libc.modulemap" {
				data, e := os.ReadFile(lib + sub + "/" + name)
				must(e)
				must(os.WriteFile(dest, []byte(strings.ReplaceAll(string(data), "  header ", "  textual header ")), 0644))
				continue
			}
			target := lib + sub + "/" + name
			if prior, err := os.Readlink(dest); err == nil && prior != target {
				must(os.Remove(dest))
			}
			if err := os.Symlink(target, dest); !os.IsExist(err) {
				must(err)
			}
		}
	}
	must(os.MkdirAll(d+"/headers", 0755))
	entries, e := os.ReadDir(cpp)
	must(e)
	for _, entry := range entries {
		if entry.Name() == "module.modulemap" {
			continue
		}
		e := os.Symlink(cpp+"/"+entry.Name(), d+"/headers/"+entry.Name())
		if !os.IsExist(e) {
			must(e)
		}
	}
}

func snapshot(t *testing.T, root, d string, run runner) {
	for _, input := range []websdk.Input{websdk.Swift, websdk.Sources} {
		file, release, err := input.Open(t.Context(), root)
		check(t)(err)
		defer release()
		run(d, "tar", "-xzf", file)
	}
}

func modules(t *testing.T, root, d, stage, include string, run func(string, string, ...string)) {
	bin := d + "/" + websdk.Compiler + "/usr/bin"
	out := d + "/browser"
	if e := os.MkdirAll(out, 0755); e != nil {
		t.Fatal(e)
	}
	src := root + "/platforms/web/trial"
	if stage == "plugin" {
		host := bin + "/../lib/swift/host"
		files, e := filepath.Glob(d + "/swift-" + websdk.Development + "/lib/Macros/Sources/SwiftMacros/*.swift")
		if e != nil {
			t.Fatal(e)
		}
		for i, file := range files {
			if filepath.Base(file) == "SwiftifyImportMacro.swift" {
				data, e := os.ReadFile(file)
				if e != nil {
					t.Fatal(e)
				}
				files[i] = out + "/SwiftifyImportMacro.swift"
				if e := os.WriteFile(files[i], []byte(replaceOnce(t, string(data), `"std.__1.",`, `"std.__1.", "std.__2.",`)), 0644); e != nil {
					t.Fatal(e)
				}
			}
		}
		run(out, bin+"/swiftc", append([]string{"-emit-library", "-module-name", "SwiftMacros", "-I", host, "-L",
			host, "-Xlinker", "-rpath", "-Xlinker", host, "-o", "libSwiftMacros.so"}, files...)...)
		return
	}
	resources := d + "/products/web.swift-sdk"
	land := stage == "land-paint"
	pelagia := stage == "pelagia-paint"
	notes := stage == "notes-paint"
	if land || pelagia || notes {
		stage = "ui-paint"
	}
	if stage == "paint" || stage == "showpaint" || stage == "ui-paint" || stage == "ui-text" || stage == "web-host" {
		resources = out + "/resources"
	}
	flags := []string{"-target", "wasm32-unknown-emscripten", "-resource-dir", resources, "-sdk",
		d + "/install/emscripten/cache/sysroot", "-Xfrontend", "-internalize-at-link", "-swift-version", "6",
		"-parse-as-library", "-package-name", "Nucleus", "-whole-module-optimization", "-O",
		"-module-alias", "WasmLibc=EmscriptenLibc", "-emit-object"}
	if stage == "web-host" || (stage == "ui-paint" && !land) {
		kit := d + "/products/web.javascriptkit"
		flags = append(flags, "-I", kit, "-I", kit+"/_CJavaScriptKit", "-I", kit+"/_CJavaScriptEventLoop")
	}
	flags = append(flags, "-I", out)
	if stage == "web-host" {
		// This module has no Skia headers, renderer or application sources.
		graph := resolveModules(t)
		flags = append(flags, uiImports(root, out)...)
		flags = append(flags, graph.arguments("NucleusWebHost")...)
		run(out, bin+"/swiftc", append(flags, graph.sources(t, root, "NucleusWebHost")...)...)
		return
	}
	if stage == "ui-app" {
		graph := resolveModules(t)
		for _, name := range graph.app {
			args := append(flags, uiImports(root, out)...)
			args = append(args, graph.arguments(name)...)
			run(out, bin+"/swiftc", append(args, graph.sources(t, root, name)...)...)
		}
		// The portable umbrella selects the host installed by the loader.
		args := append(flags, uiImports(root, out)...)
		args = append(args, graph.arguments("Nucleus")...)
		run(out, bin+"/swiftc", append(args, root+"/"+graph.graph.Module("Nucleus").Path+"/Nucleus.swift")...)
		return
	}
	if stage == "ui-deps" || stage == "ui-module" {
		buildUI(t, root, d, out, bin, stage, flags, run)
		return
	}
	if stage == "modules" {
		graph := resolveModules(t)
		for _, name := range graph.frame {
			files := graph.sources(t, root, name)
			args := append(flags, graph.arguments(name)...)
			run(out, bin+"/swiftc", append(args, files...)...)
		}
		run(out, bin+"/swiftc", append(flags, "-module-name", "Frame", "-I", src, "-D", "LINK_GRAPHITE",
			root+"/integration-tests/wasm-frame/main.swift", src+"/Batch.swift", src+"/Jobs.swift", src+"/FrameStream.swift", "-o", "Frame.o")...)
		return
	}
	bridge := root + "/core/swift/Sources/SkiaGraphite/cxx"
	// This snapshot treats the two Swift ownership annotations as duplicates.
	const header = "/include/SkiaGraphite/Graphite.hpp"
	module := "/include/SkiaGraphiteBridge.modulemap"
	data, e := os.ReadFile(bridge + header)
	if e != nil {
		t.Fatal(e)
	}
	mapping, e := os.ReadFile(bridge + module)
	if e != nil {
		t.Fatal(e)
	}
	bridge = out
	if e := os.MkdirAll(filepath.Dir(bridge+header), 0755); e != nil {
		t.Fatal(e)
	}
	if stage == "ui-text" || stage == "ui-paint" {
		// The textual libc++ view needs a single owner for std::string.
		module = "/include/UI.modulemap"
		mapping = []byte(replaceOnce(t, string(mapping), "    export *", `    header "../TextLayoutBuilder.hpp"
    export *`))
		if notes {
			module = "/include/Notes.modulemap"
			mapping = []byte(replaceOnce(t, string(mapping), "    export *", "    header \""+src+"/WebImage.hpp\"\n    export *"))
			flags = append(flags, "-Xcc", "-I"+out+"/include")
		}
	}
	if e := os.WriteFile(bridge+module, mapping, 0644); e != nil {
		t.Fatal(e)
	}
	if e := os.WriteFile(bridge+header, []byte(strings.ReplaceAll(string(data), "SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED", "SWIFT_SELF_CONTAINED")), 0644); e != nil {
		t.Fatal(e)
	}
	sys := d + "/install/emscripten/cache/sysroot/include"
	headerView(func(e error) {
		if e != nil {
			t.Fatal(e)
		}
	}, out, d+"/products/web.swift-sdk", sys+"/c++/v1", "emscripten")
	flags = append(flags, "-load-plugin-library", out+"/libSwiftMacros.so")
	flags = append(flags, "-Xcc", "-nostdinc++", "-Xcc", "-isystem", "-Xcc", out+"/headers", "-Xcc", "-isystem", "-Xcc", sys+"/compat")
	object := "Paint.o"
	if stage == "ui-text" || stage == "ui-paint" {
		flags = append(flags, uiImports(root, out)...)
		flags = append(flags, "-Xcc", "-fmodule-map-file="+out+"/Text.modulemap")
		if stage == "ui-text" {
			header, e := os.ReadFile(root + "/core/render-cxx/skia/include/nucleus/text/TextLayoutBuilder.hpp")
			if e != nil {
				t.Fatal(e)
			}
			// This Swift snapshot imports libc++'s optional.value as a borrowed
			// pointer. Copy each scalar result while the C++ optional lives.
			backend, e := os.ReadFile(root + "/core/swift/Sources/TextBackend/SkiaTextLayoutBackend.swift")
			if e != nil {
				t.Fatal(e)
			}
			source := replaceOnce(t, string(backend), "internal import TextBackendNative", "package import SkiaGraphiteBridge")
			source = replaceOnce(t, source, "color: Trace.Color.green) {", "color: Trace.Color.green) { () -> TextBackendLayout? in")
			for _, field := range []struct{ name, kind string }{{"created", "CreatedLayout"}, {"position", "TextPosition"}, {"caret", "TextCaret"}} {
				header = append(header, []byte("\nnamespace nucleus::text { inline bool unpack"+field.kind+"(const std::optional<"+field.kind+">& value, "+field.kind+"& out) noexcept { if (!value) return false; out = *value; return true; } }\n")...)
				indent := "        "
				if field.name == "created" {
					indent += "    "
				}
				call := "guard nucleus.text.unpack" + field.kind + "("
				source = replaceOnce(t, source, "guard\n"+indent+"    let "+field.name+" = ", "var "+field.name+" = nucleus.text."+field.kind+"()\n"+indent+call)
				before, tail, _ := strings.Cut(source, call)
				expr, after, ok := strings.Cut(tail, ").value\n")
				if !ok {
					t.Fatal("missing optional result", field.name)
				}
				source = before + call + expr + "), &" + field.name + ")\n" + after
			}
			if e := os.WriteFile(out+"/SkiaTextLayoutBackend.swift", []byte(source), 0644); e != nil {
				t.Fatal(e)
			}
			if e := os.WriteFile(out+"/TextLayoutBuilder.hpp", []byte(strings.ReplaceAll(string(header), "SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED", "SWIFT_SELF_CONTAINED")), 0644); e != nil {
				t.Fatal(e)
			}
			mapping := `module TextRenderingBridge { requires cplusplus header "` + root + `/core/swift/Sources/TextRenderingBridge/include/TextRenderingBridge/TextRenderingBridge.hpp" export * }`
			if e := os.WriteFile(out+"/Text.modulemap", []byte(mapping), 0644); e != nil {
				t.Fatal(e)
			}
			run(out, bin+"/swiftc", append(flags, "-module-name", "TextBackend", "-cxx-interoperability-mode=default",
				"-Xcc", "-std=c++20", "-Xcc", "-I"+include, "-Xcc", "-fmodule-map-file="+bridge+module,
				"-emit-module", "-emit-module-path", "TextBackend.swiftmodule", out+"/SkiaTextLayoutBackend.swift", "-o", "TextBackend.o")...)
			return
		}
		if notes {
			// Compile outside the framework package with the browser adapter
			// replacing the native provider. Keep the application unchanged.
			client := append([]string{}, flags...)
			for i, arg := range client {
				if arg == "-package-name" {
					client[i+1] = "FieldNotes"
				}
			}
			app := resolveModules(t).graph.Module("FieldNotes")
			run(out, bin+"/swiftc", append(client, "-module-name", app.Name,
				root+"/"+app.Path+"/FieldNotes.swift", root+"/"+app.Path+"/NotebookServices.swift",
				src+"/NotebookProvider.swift", "-o", "FieldNotes.o")...)
		}
		flags = append(flags, "-I", src, root+"/platforms/web/Sources/WebRendering/RetainedPaint.swift", src+"/UIHost.swift")
		object = "UI.o"
		if land {
			files := landscapeSources(t, src, out)
			flags = append(append(flags, "-D", "LANDSCAPE"), files...)
			object = "Land.o"
		} else if notes {
			flags = append(flags, "-D", "WEB_APPLICATION")
			object = "NotesHost.o"
		} else {
			view := "Controls.swift"
			if pelagia {
				view = "Pelagia.swift"
				object = "Pelagia.o"
			}
			flags = append(flags, src+"/"+view, src+"/StudioApp.swift")
		}
	}
	if stage == "showpaint" {
		flags = append(flags, "-I", src, src+"/Showcase.swift")
		object = "ShowPaint.o"
	}
	if stage != "ui-paint" {
		flags = append(flags, src+"/Renderer.swift")
	}
	run(out, bin+"/swiftc", append(flags, "-module-name", "TrialRenderer", "-cxx-interoperability-mode=default",
		"-Xcc", "-std=c++20", "-Xcc", "-I"+include, "-Xcc", "-fmodule-map-file="+bridge+module,
		root+"/core/swift/Sources/Renderer/render/PaintRasterizer.swift", "-o", object)...)
}

func replaceOnce(t *testing.T, source, old, replacement string) string {
	t.Helper()
	if strings.Count(source, old) != 1 {
		t.Fatalf("expected one trial adaptation site for %q", old)
	}
	return strings.Replace(source, old, replacement, 1)
}
