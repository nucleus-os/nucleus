// Package webtrial keeps the opt-in browser experiment out of product keys.
package webtrial

import (
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

type runner func(string, string, ...string)

func check(t *testing.T) func(error) {
	return func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
}
func TestBrowser(t *testing.T) {
	stage := os.Getenv("WEB_TRIAL")
	if stage == "" {
		t.Skip("opt-in WebGPU experiment")
	}
	root, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	d := root + "/.nucleus/web-trial"
	src := root + "/platforms/web/trial"
	must := check(t)
	must(os.MkdirAll(d, 0755))
	switch stage {
	case "build", "qualify", "qualify-wayland":
		suite(t, root, d, src, stage)
		return
	case "prepare":
		for _, part := range strings.Fields("setup port webgpu-sdk snapshot sdk sources skia ui-paragraph configure stdlib plugin macros") {
			t.Log("Preparing", part)
			runStage(t, root, d, src, part)
		}
		return
	}
	runStage(t, root, d, src, stage)
}
func runStage(t *testing.T, root, d, src, stage string) {
	if stage == "linux-notebook" || stage == "linux-notebook-check" || stage == "macos-notebook" {
		nativeNotebook(t, root, d, src, stage)
		return
	}
	ctx := t.Context()
	must := check(t)
	node, err := exec.LookPath("node")
	must(err)
	env := []string{
		"PATH=" + d + "/install/bin:" + filepath.Dir(node) + ":/usr/bin:/bin",
		"HOME=" + d, "EMSDK_NODE=" + node, "EM_NODE_JS=" + node,
		"EM_LLVM_ROOT=" + d + "/install/bin", "EM_BINARYEN_ROOT=" + d + "/install", "EMCC_CORES=6",
	}
	run := func(dir, path string, args ...string) {
		c := process.Command{Path: path, Args: args, Dir: dir, Env: env, Isolated: true}.Exec()
		c.Stdout = os.Stdout
		c.Stderr = os.Stderr
		must(c.Run())
	}
	em := d + "/install/emscripten"
	sk := d + "/skia"
	sdk := d + "/swift-6.4.3-RELEASE_wasm.artifactbundle/swift-6.4.3-RELEASE_wasm/wasm32-unknown-wasip1"
	lib := sdk + "/swift.xctoolchain/usr/lib/swift_static"
	bridge := root + "/core/swift/Sources/SkiaGraphite/cxx"
	swiftSource := d + "/swift-51bb1b87378c36f0b1dc9cfbb5491d6bb4af3ac2"
	objects := []string{}
	export := []string{"build", "wasm.frame"}
	graph := resolveModules(t)
	for _, m := range graph.frame {
		obj := d + "/" + m + ".o"
		objects = append(objects, obj)
		export = append(export, "--output", "wasm.module."+m+":object="+obj, "--output", "wasm.module."+m+":module="+d+"/"+m+".swiftmodule")
	}
	switch stage {
	case "probe-find", "probe-ime-notes":
		run(d, "/usr/bin/clang-21", src+"/find.c", "-o", "find-bar", "-lX11", "-lXtst", "-lpng")
		guardedProbe(t, func() { chrome(t, root, d, src, stage, node) })
	case "port":
		run(d+"/emdawnwebgpu_pkg", "patch", "--batch", "--fuzz=0", "-p1", "-i", src+"/device-loss.patch")
	case "webgpu-sdk":
		a, err := acquire.Fetch(ctx, "https://github.com/gfx-rs/wgpu-native/releases/download/v29.0.1.1/wgpu-linux-x86_64-release.zip", "95a4d90c071005a98d03eab348beaa6b07e16eb00d1dcdb9f8348f75eb97ec5a")
		must(err)
		defer a.Release()
		run(d, "unzip", "-oq", a.Path, "-d", "wgpu")
	case "webgpu-build":
		run(d, "/usr/bin/clang++-21", "-std=c++20", "-O2", "-Iwgpu/include", src+"/Offscreen.cpp", "-Lwgpu/lib", "-lwgpu_native", "-o", "offscreen")
	case "offscreen", "probe-pace-pelagia", "probe-wayland-pace-pelagia", "probe-endurance-pelagia", "probe-orca-notes":
		guardedProbe(t, func() { chrome(t, root, d, src, stage, node) })
	case "serve":
		serveShowcase(t, src, d)
	case "live":
		server := http.Server{Addr: "127.0.0.1:8788", Handler: liveShowcase(src, d), ReadHeaderTimeout: 5 * time.Second}
		t.Log("Interactive WebGPU trial at http://localhost:8788/")
		t.Fatal(server.ListenAndServe())
	case "land-compare":
		landscapeParity(t, d)
	case "notes":
		server := http.Server{Addr: "127.0.0.1:8792", Handler: serveApp(src, d, "notes", "orbit"), ReadHeaderTimeout: 5 * time.Second}
		t.Log("Field Notes at http://localhost:8792/")
		t.Fatal(server.ListenAndServe())
	case "land":
		server := http.Server{Addr: "127.0.0.1:8790", Handler: serveApp(src, d, "land", "host"), ReadHeaderTimeout: 5 * time.Second}
		t.Log("NucleusUI landscape at http://localhost:8790/")
		t.Fatal(server.ListenAndServe())
	case "pelagia":
		server := http.Server{Addr: "127.0.0.1:8791", Handler: serveApp(src, d, "pelagia", "orbit"), ReadHeaderTimeout: 5 * time.Second}
		t.Log("Pelagia at http://localhost:8791/")
		t.Fatal(server.ListenAndServe())
	case "orbit":
		server := http.Server{Addr: "127.0.0.1:8789", Handler: serveApp(src, d, "orbit", "orbit"), ReadHeaderTimeout: 5 * time.Second}
		t.Log("NucleusUI at http://localhost:8789/")
		t.Fatal(server.ListenAndServe())
	case "ui-paragraph":
		run(sk, d+"/ninja", "-C", "out", "-j6", "skparagraph")
	case "ui-native":
		chain, e := role.FindLinuxToolchain(ctx)
		must(e)
		textNative(t, root, d, chain.Usr()+"/include", run)
	case "modules", "paint", "plugin", "showpaint", "ui-deps", "ui-module", "ui-app", "ui-kit", "web-host", "ui-text", "ui-paint", "land-paint", "pelagia-paint", "notes-paint":
		modules(t, root, d, stage, d+"/stdlib/lib/swift/clang/include", run)
	case "snapshot", "configure", "stdlib":
		snapshot(t, d, stage, run)
	case "runtime":
		gen := d + "/generated/swift/Runtime"
		must(os.MkdirAll(gen, 0755))
		config, e := os.ReadFile(swiftSource + "/include/swift/Runtime/CMakeConfig.h.in")
		must(e)
		must(os.WriteFile(gen+"/CMakeConfig.h", []byte(strings.NewReplacer("@SWIFT_VERSION_MAJOR@", "6", "@SWIFT_VERSION_MINOR@", "4").Replace(string(config))), 0644))
		run(d, em+"/em++", "-c", "-O2", "-std=c++20", "-fno-exceptions", "-DSWIFT_THREADING_NONE=1",
			"-DSWIFT_STDLIB_HAS_STDIN=1", "-DLLVM_DISABLE_ABI_BREAKING_CHECKS_ENFORCING=1", "-DNDEBUG",
			"-I"+d+"/generated", "-I"+swiftSource+"/include", "-I"+swiftSource+"/stdlib/public/SwiftShims",
			"-I/usr/lib/llvm-22/include", swiftSource+"/stdlib/public/stubs/Random.cpp",
			swiftSource+"/stdlib/public/stubs/Stubs.cpp",
			swiftSource+"/stdlib/public/CommandLineSupport/CommandLine.cpp")
	case "sources":
		a, e := acquire.Fetch(ctx,
			"https://codeload.github.com/swiftlang/swift/tar.gz/51bb1b87378c36f0b1dc9cfbb5491d6bb4af3ac2",
			"7a43b7782a66c870a56567068f1b9169826cef727efba33e2cfd4aa1d18605f3")
		must(e)
		defer a.Release()
		run(d, "tar", "-xzf", a.Path)
		run(swiftSource, "patch", "-p1", "--batch", "--fuzz=0", "-i", src+"/swift-browser.patch")
	case "macros":
		chain, e := role.FindLinuxToolchain(ctx)
		must(e)
		host := chain.Usr() + "/lib/swift/host"
		env = append(env, "PATH="+chain.Bin+":"+os.Getenv("PATH"))
		inputs, e := filepath.Glob(swiftSource + "/lib/Macros/Sources/SwiftMacros/*.swift")
		must(e)
		run(d, chain.Bin+"/swiftc", append([]string{"-emit-library", "-module-name", "SwiftMacros", "-I", host,
			"-L", host, "-Xlinker", "-rpath", "-Xlinker", host, "-o", "libSwiftMacros.so"}, inputs...)...)
	case "rasterizer", "drawing":
		chain, e := role.FindLinuxToolchain(ctx)
		must(e)
		if stage == "drawing" {
			run(d, em+"/em++", "-c", "-O2", "-std=c++20", "-fwasm-exceptions", "-I"+bridge+"/include",
				"-I"+chain.Usr()+"/include", "-I"+sk, "-DSK_GRAPHITE", "-DSK_DAWN", "-DSK_FORCE_8_BYTE_ALIGNMENT",
				"-DSKVX_DISABLE_SIMD", "-DSK_DISABLE_TRACING", "-DSK_TRIVIAL_ABI=[[clang::trivial_abi]]", "-DNDEBUG",
				bridge+"/Drawing.cpp", "-o", "Drawing.o")
			return
		}
		env = append(env, "PATH="+chain.Bin+":"+os.Getenv("PATH"))
		cpp := sdk + "/WASI.sdk/include/c++/v1"
		headerView(must, d, lib, cpp, "wasi")
		run(d, chain.Bin+"/swiftc", "-target", "wasm32-unknown-wasip1", "-swift-version", "6", "-O",
			"-static-stdlib", "-sdk", sdk+"/WASI.sdk", "-resource-dir", d+"/resources", "-I", d, "-parse-as-library",
			"-package-name", "Nucleus", "-whole-module-optimization", "-cxx-interoperability-mode=default", "-Xcc",
			"-std=c++20", "-Xcc", "-nostdinc++", "-Xcc", "-isystem", "-Xcc", d+"/headers", "-Xcc",
			"-D_WASI_EMULATED_SIGNAL", "-Xcc", "-I"+chain.Usr()+"/include", "-Xcc",
			"-fmodule-map-file="+bridge+"/include/SkiaGraphiteBridge.modulemap",
			root+"/core/swift/Sources/Renderer/render/PaintRasterizer.swift", src+"/Renderer.swift",
			"-module-name", "TrialRenderer", "-emit-object", "-o", "Paint.o", "-load-plugin-library",
			d+"/libSwiftMacros.so")
	case "linux-deps", "linux-text", "linux-land", "linux-check", "linux-run":
		linuxTrial(t, root, d, src, bridge, stage)
	case "native":
		c := exec.CommandContext(ctx, "collider", "build", "skia.prebuilt.linux-x86_64", "--output", "skia.prebuilt.linux-x86_64:tree="+d+"/native")
		c.Stdout = os.Stdout
		c.Stderr = os.Stderr
		must(c.Run())
		run(d, "tar", "-xf", "native")
		libs, e := filepath.Glob(d + "/lib/*.a")
		must(e)
		args := []string{"-std=c++20", "-O2", "-DNDEBUG", "-fno-rtti", "-Iinclude/skia", src + "/draw.cpp", "-o", "reference", "-Wl,--start-group"}
		run(d, "/usr/bin/clang++-21", append(append(args, libs...), "-Wl,--end-group", "-lfontconfig", "-lpthread", "-ldl")...)
		run(d, d+"/reference")
	case "draw", "combine", "renderer", "browser", "showcase", "ui-link", "land-link", "pelagia-link", "notes-link":
		linkBrowser(t, d, src, stage, bridge, lib, objects, run)
	case "probe-notes", "probe-orbit", "probe-pelagia", "probe-wayland-orbit", "probe-land", "probe-wayland-land", "probe-reference",
		"probe-wayland-adapter", "probe-wayland-clear", "probe-wayland-copy", "probe-wayland-import", "probe-wayland-layout",
		"probe-wayland-sky", "probe-wayland-images", "probe-wayland-glass", "probe-wayland-motion",
		"probe-default", "probe-headless", "probe-clear", "probe-copy", "probe-import", "probe-layout", "probe-sky", "probe-images", "probe-glass", "probe-motion",
		"view", "view-chrome", "view-vulkan", "direct", "graphite", "single", "split", "canvas", "hybrid", "control", "upstream",
		"canvas512", "hybrid512", "canvasContext", "hybridContext", "canvas768", "hybrid768",
		"canvasBound", "hybridBound", "canvasAnalytic", "canvasBoundAnalytic", "hybridBoundAnalytic",
		"canvasTiles", "hybridTiles", "canvasCompact", "hybridCompact",
		"canvasCompactMotion", "hybridCompactMotion", "canvasBoundAnalyticMotion", "hybridBoundAnalyticMotion",
		"canvasCompactTextMotion", "hybridCompactTextMotion", "canvasBoundAnalyticTextMotion", "hybridBoundAnalyticTextMotion":
		chrome(t, root, d, src, stage, node)
	case "swift", "cxx", "bare", "freestanding", "headers":
		c := exec.CommandContext(ctx, "collider", export...)
		c.Stdout = os.Stdout
		c.Stderr = os.Stderr
		must(c.Run())
		chain, e := role.FindLinuxToolchain(ctx)
		must(e)
		env = append(env, "PATH="+chain.Bin+":"+os.Getenv("PATH"))
		flags := []string{"-target", "wasm32-unknown-wasip1", "-swift-version", "6", "-O", "-static-stdlib",
			"-Xfrontend", "-disable-incremental-llvm-codegen", "-sdk", sdk + "/WASI.sdk", "-resource-dir", lib,
			"-I", d, "-parse-as-library", "-package-name", "Nucleus", "-whole-module-optimization",
			root + "/integration-tests/wasm-frame/main.swift", src + "/Batch.swift"}
		if stage == "bare" {
			flags[1] = "wasm32-unknown-emscripten"
		}
		if stage == "freestanding" {
			flags[1] = "wasm32-unknown-unknown"
		}
		if stage == "headers" {
			flags = append(flags, "-cxx-interoperability-mode=default", "-Xcc", "-nostdinc++")
		}
		if stage == "cxx" {
			flags = append(flags, "-cxx-interoperability-mode=default")
		}
		run(d, chain.Bin+"/swiftc", append(flags, "-I", src, "-D", "LINK_GRAPHITE", "-emit-object", "-o", stage+".o")...)
		run(d, chain.Bin+"/swiftc", append(append(flags, "-o", stage+".wasm", "-Xlinker", "--gc-sections", "-Xclang-linker", "-resource-dir="+sdk+"/swift.xctoolchain/usr/lib/clang", "-Xclang-linker", "-mexec-model=reactor"), objects...)...)
	case "setup", "sdk", "skia":
		prepareSkia(t, d, src, stage, run)
	default:
		t.Fatal(stage)
	}
}
