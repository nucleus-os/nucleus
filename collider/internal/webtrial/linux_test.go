package webtrial

import (
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// Native comparison host. Use the native stage's pinned Linux Skia archive.
func linuxTrial(t *testing.T, root, d, src, bridge, stage string) {
	out := d + "/linux"
	must := func(err error) {
		if err != nil {
			t.Fatal(err)
		}
	}
	must(os.MkdirAll(out, 0755))
	run := func(bin string, args ...string) {
		c := exec.CommandContext(t.Context(), bin, args...)
		c.Dir = out
		c.Stdout = os.Stdout
		c.Stderr = os.Stderr
		must(c.Run())
	}
	glob := func(pattern string) []string {
		files, err := filepath.Glob(pattern)
		must(err)
		if len(files) == 0 {
			t.Fatal(pattern)
		}
		return files
	}
	if stage == "linux-notebook-check" {
		mux := http.NewServeMux()
		mux.HandleFunc("GET /survey.txt", asset(src+"/survey.txt"))
		mux.Handle("GET /redirect", http.RedirectHandler("/survey.txt", http.StatusFound))
		mux.HandleFunc("GET /oversized", func(w http.ResponseWriter, r *http.Request) {
			_, _ = w.Write(make([]byte, 65537))
		})
		server := httptest.NewServer(mux)
		defer server.Close()
		survey, err := os.ReadFile(src + "/survey.txt")
		must(err)
		run("./notebook", t.TempDir(), server.URL, string(survey))
		return
	}
	if stage == "linux-check" {
		run("./landscape", "--check")
		run("xvfb-run", "-a", "-s", "-screen 0 1600x1200x24", "env", "GDK_BACKEND=x11", "GDK_DISABLE=gl,vulkan,dmabuf", "GTK_A11Y=none", "timeout", "20", "./landscape", "--window-check")
		return
	}
	if stage == "linux-run" {
		run("./landscape")
		return
	}
	chain, err := role.FindLinuxToolchain(t.Context())
	must(err)
	swift := chain.Usr() + "/bin/swiftc"
	text := root + "/core/render-cxx/skia"
	native := root + "/core/swift/Sources/"
	tb := native + "TextRenderingBridge"
	graph := resolveModules(t)
	if stage == "linux-notebook" {
		app := filepath.Join(root, graph.graph.Module("FieldNotes").Path)
		run(swift, "-swift-version", "6", "-parse-as-library", app+"/NotebookServices.swift",
			app+"/NotebookProvider.swift", src+"/NotebookCheck.swift", "-o", "notebook")
		return
	}
	secure := filepath.Join(root, graph.graph.Module("SecureMemoryC").Path)
	tracy := root + "/bindings/tracy/Sources/TracyBridge"
	sk := d + "/include/skia"
	flags := []string{"-swift-version", "6", "-parse-as-library", "-package-name", "Nucleus", "-whole-module-optimization", "-O", "-I", out}
	flags = append(flags, uiImports(root, out)...)
	build := func(name string, files []string) {
		t.Log("Building", name)
		args := append(append(flags, "-emit-object"), graph.arguments(name)...)
		run(swift, append(args, files...)...)
	}
	cpp := []string{"-std=c++20", "-O2", "-fno-rtti", "-DNDEBUG", "-DSK_GRAPHITE", "-DSK_VULKAN", "-I" + chain.Usr() + "/include", "-I" + bridge, "-I" + bridge + "/include", "-I" + text + "/include", "-I" + tb + "/include", "-I" + sk, "-I" + sk + "/third_party/externals/icu/source/common", "-c"}
	if stage == "linux-deps" {
		must(os.WriteFile(out+"/Secure.modulemap", []byte(`module SecureMemoryC { header "`+secure+`/include/SecureMemoryC.h" export * }`), 0644))
		run("clang-21", "-O2", "-I"+secure+"/include", "-c", secure+"/SecureMemoryC.c")
		run("clang++-21", "-std=c++20", "-O2", "-I"+tracy+"/include", "-c", tracy+"/TraceBridge.cpp", tracy+"/SystemTraceMarkers.cpp")
		build("Tracy", []string{root + "/bindings/tracy/Sources/Tracy/Trace.swift"})
		for _, name := range slices.Concat(graph.frame, graph.ui, []string{"NucleusUI"}) {
			files := graph.sources(t, root, name)
			for i, file := range files {
				if filepath.Base(file) == "GraphicsContext.swift" {
					files[i] = effectContext(t, root, out, file)
				}
			}
			build(name, files)
		}
		return
	}
	flags = append(flags, "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20", "-Xcc", "-I"+chain.Usr()+"/include", "-Xcc", "-fmodule-map-file="+bridge+"/include/SkiaGraphiteBridge.modulemap", "-Xcc", "-fmodule-map-file="+out+"/Text.modulemap")
	if stage == "linux-text" {
		must(os.WriteFile(out+"/Text.modulemap", []byte(`module TextRenderingBridge { requires cplusplus header "`+tb+`/include/TextRenderingBridge/TextRenderingBridge.hpp" export * }
module TextBackendNative { requires cplusplus header "`+text+`/include/nucleus/text/TextLayoutBuilder.hpp" export * }`), 0644))
		trialFont(t, text, out, "../skia/resources/fonts/Roboto-Regular.ttf")
		run("clang++-21", append(cpp, bridge+"/Drawing.cpp", out+"/TextRegistry.cpp", text+"/skia_text_backend.cpp", tb+"/TextRenderingBridge.cpp")...)
		build("TextBackend", glob(native+"TextBackend/*.swift"))
		return
	}
	pkg := func(arg string) []string {
		data, err := exec.CommandContext(t.Context(), "pkg-config", arg, "gtk4").Output()
		must(err)
		return strings.Fields(string(data))
	}
	run("clang++-21", append(append(cpp, pkg("--cflags")...), src+"/Linux.cpp")...)
	args := append(flags, "-I", src, "-D", "LANDSCAPE", "-emit-object", "-module-name", "TrialRenderer", "-o", "Land.o", native+"Renderer/render/PaintRasterizer.swift", src+"/UIHost.swift")
	run(swift, append(args, landscapeSources(t, src, out)...)...)
	args = []string{"-o", "landscape"}
	for _, name := range slices.Concat(graph.frame, graph.ui, strings.Fields("NucleusUI TextBackend SecureMemoryC Tracy TraceBridge SystemTraceMarkers TextRegistry TextRenderingBridge skia_text_backend Land Linux Drawing")) {
		args = append(args, name+".o")
	}
	args = append(args, "-Xlinker", "--start-group")
	args = append(args, glob(d+"/lib/*.a")...)
	args = append(args, "-Xlinker", "--end-group", "-lstdc++", "-lfontconfig", "-ldl")
	run(swift, append(args, pkg("--libs")...)...)
}
