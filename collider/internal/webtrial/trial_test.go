// Package webtrial keeps the opt-in browser experiment out of product keys.
package webtrial

import (
	"bufio"
	"context"
	"encoding/json"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
)

func TestBrowser(t *testing.T) {
	stage := os.Getenv("WEB_TRIAL")
	if stage == "" {
		t.Skip("opt-in WebGPU experiment")
	}
	ctx := t.Context()
	root, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	d := root + "/.nucleus/web-trial"
	src := root + "/platforms/web/trial"
	must := func(err error) {
		if err != nil {
			t.Fatal(err)
		}
	}
	must(os.MkdirAll(d, 0755))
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
	port := d + "/emdawnwebgpu_pkg"
	sk := d + "/skia"
	sdk := d + "/swift-6.4.3-RELEASE_wasm.artifactbundle/swift-6.4.3-RELEASE_wasm/wasm32-unknown-wasip1"
	lib := sdk + "/swift.xctoolchain/usr/lib/swift_static"
	bridge := root + "/core/swift/Sources/NucleusSkiaGraphite/cxx"
	swiftSource := d + "/swift-51bb1b87378c36f0b1dc9cfbb5491d6bb4af3ac2"
	objects := []string{}
	export := []string{"build", "wasm.frame"}
	for _, m := range strings.Fields("NucleusGraphics NucleusSynchronization NucleusWindowing NucleusGeometry NucleusTextMetrics NucleusPresentation NucleusRendering NucleusComposition NucleusRenderModel NucleusFramePlanning") {
		obj := d + "/" + m + ".o"
		objects = append(objects, obj)
		export = append(export, "--output", "wasm.module."+m+":object="+obj, "--output", "wasm.module."+m+":module="+d+"/"+m+".swiftmodule")
	}
	switch stage {
	case "serve":
		serveShowcase(t, src, d)
	case "live":
		server := http.Server{Addr: "127.0.0.1:8788", Handler: liveShowcase(src, d), ReadHeaderTimeout: 5 * time.Second}
		t.Log("Interactive WebGPU trial at http://localhost:8788/")
		t.Fatal(server.ListenAndServe())
	case "land-compare":
		landscapeParity(t, d)
	case "land":
		server := http.Server{Addr: "127.0.0.1:8790", Handler: serveApp(src, d, "land", "host"), ReadHeaderTimeout: 5 * time.Second}
		t.Log("NucleusUI landscape at http://localhost:8790/")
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
	case "modules", "paint", "plugin", "showpaint", "ui-deps", "ui-module", "ui-text", "ui-paint", "land-paint":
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
			"-fmodule-map-file="+bridge+"/include/NucleusSkiaGraphiteBridge.modulemap",
			root+"/core/swift/Sources/NucleusRenderer/render/PaintRasterizer.swift", src+"/Renderer.swift",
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
	case "draw", "combine", "renderer", "browser", "showcase", "ui-link", "land-link":
		ui := stage == "ui-link" || stage == "land-link"
		flags := []string{
			"--use-port=" + port + "/emdawnwebgpu.port.py", "-std=c++20", "-fwasm-exceptions", "-fno-rtti", "-O2",
			"-I" + sk, "-DSK_GRAPHITE", "-DSK_DAWN", "-DSK_FORCE_8_BYTE_ALIGNMENT", "-DSKVX_DISABLE_SIMD",
			"-DSK_DISABLE_TRACING", "-DSK_TRIVIAL_ABI=[[clang::trivial_abi]]", "-DNDEBUG", src + "/draw.cpp",
			"--embed-file", sk + "/resources/fonts/Roboto-Regular.ttf@/font.ttf",
			"-sMODULARIZE", "-sEXPORT_ES6", "-sALLOW_MEMORY_GROWTH", "-sSTACK_SIZE=1048576",
			"-sENVIRONMENT=web", "-sEXPORTED_RUNTIME_METHODS=HEAPU8", "--no-entry",
		}
		for _, a := range strings.Fields("skia skcms skshaper skunicode_icu skunicode_core icu harfbuzz freetype2 png zlib") {
			flags = append(flags, sk+"/out/lib"+a+".a")
		}
		output := "draw.mjs"
		if stage == "browser" || stage == "showcase" || ui {
			output = "browser.mjs"
			paint := "browser/Paint.o"
			if stage == "showcase" {
				output = "showcase.mjs"
				paint = "browser/ShowPaint.o"
				flags = append(flags, "-DSHOWCASE")
			}
			if ui {
				output = "orbit.mjs"
				paint = "browser/UI.o"
				if stage == "land-link" {
					output = "land.mjs"
					paint = "browser/Land.o"
					flags = append(flags, "-sEXPORTED_FUNCTIONS=_reportUI")
				}
				flags = append(flags, "-DUI_TRIAL", sk+"/out/libskparagraph.a", "-lswift_RegexParser")
				for _, path := range uiDeps {
					flags = append(flags, "browser/Nucleus"+filepath.Base(path)+".o")
				}
				for _, name := range strings.Fields("Tracy TraceBridge SystemTraceMarkers Secure NucleusUI NucleusTextBackend TextRegistry skia_text_backend TextRenderingBridge") {
					flags = append(flags, "browser/"+name+".o")
				}
			}
			runtime := d + "/stdlib/lib/swift/emscripten"
			chain, e := role.FindLinuxToolchain(ctx)
			must(e)
			for _, obj := range objects {
				if ui && filepath.Base(obj) == "NucleusRenderModel.o" {
					flags = append(flags, "browser/UIModel.o")
					continue
				}
				flags = append(flags, "browser/"+filepath.Base(obj))
			}
			if !ui {
				flags = append(flags, "browser/Frame.o", "-sEXPORTED_FUNCTIONS=_batch,_submitFrame,_completeFrame,_render,_serviceJob,_malloc,_free")
			}
			flags = append(flags, "-DTRIAL_RENDERER", "-DBROWSER_RUNTIME", "-I"+bridge, "-I"+bridge+"/include",
				"-I"+chain.Usr()+"/include", paint, "Drawing.o", runtime+"/wasm32/swiftrt.o",
				"-L"+runtime, "-lswiftCore", "-lswift_Concurrency", "-lswiftEmscriptenLibc", "-lswiftCxx",
				"-lswift_StringProcessing", "-lswiftCommandLineSupport",
				"-sDEFAULT_LIBRARY_FUNCS_TO_INCLUDE=$lengthBytesUTF8,$stringToUTF8")
		} else if stage != "draw" {
			output = "unadapted.mjs"
			if stage == "renderer" {
				output = "single.mjs"
				chain, e := role.FindLinuxToolchain(ctx)
				must(e)
				flags = append(flags, "-DTRIAL_RENDERER", "-I"+bridge, "-I"+bridge+"/include",
					"-I"+chain.Usr()+"/include", "Paint.o", "Drawing.o", "CommandLine.o", "Random.o", "Stubs.o",
					"-sEXPORTED_FUNCTIONS=_batch,_submitFrame,_completeFrame,_render")
			}
			flags = append(flags, objects...)
			flags = append(flags, "swift.o", lib+"/wasi/wasm32/swiftrt.o", "-L"+lib+"/wasi",
				"-lswiftCore", "-lswift_Concurrency", "-lswiftSynchronization", "-lswiftWASILibc",
				"-lswift_StringProcessing", "-Wl,--export=batch", "-Wl,--export=submitFrame", "-Wl,--export=completeFrame")
		}
		run(d, em+"/em++", append(flags, "-o", output)...)
	case "probe-orbit", "probe-wayland-orbit", "probe-land", "probe-wayland-land", "probe-reference",
		"probe-wayland-adapter", "probe-wayland-clear", "probe-wayland-copy", "probe-wayland-import", "probe-wayland-layout",
		"probe-wayland-sky", "probe-wayland-images", "probe-wayland-glass", "probe-wayland-motion",
		"probe-default", "probe-headless", "probe-clear", "probe-copy", "probe-import", "probe-layout", "probe-sky", "probe-images", "probe-glass", "probe-motion",
		"view", "view-chrome", "view-vulkan", "direct", "graphite", "single", "split", "canvas", "hybrid", "control", "upstream",
		"canvas512", "hybrid512", "canvasContext", "hybridContext", "canvas768", "hybrid768",
		"canvasBound", "hybridBound", "canvasAnalytic", "canvasBoundAnalytic", "hybridBoundAnalytic",
		"canvasTiles", "hybridTiles", "canvasCompact", "hybridCompact",
		"canvasCompactMotion", "hybridCompactMotion", "canvasBoundAnalyticMotion", "hybridBoundAnalyticMotion",
		"canvasCompactTextMotion", "hybridCompactTextMotion", "canvasBoundAnalyticTextMotion", "hybridBoundAnalyticTextMotion":
		render := os.Getenv("NUCLEUS_TEST_DRM_RENDER_NODE")
		if !regexp.MustCompile("^/dev/dri/renderD[0-9]+$").MatchString(render) {
			t.Fatal("select the qualified render node")
		}
		pci, e := filepath.EvalSymlinks("/sys/class/drm/" + filepath.Base(render) + "/device")
		must(e)
		cards, e := filepath.Glob(pci + "/drm/card[0-9]*")
		must(e)
		if len(cards) != 1 {
			t.Fatal("ambiguous card")
		}
		info, e := os.ReadFile("/proc/driver/nvidia/gpus/" + filepath.Base(pci) + "/information")
		must(e)
		model := regexp.MustCompile("(?m)^Model:\\s+(.+)$").FindSubmatch(info)
		minor := regexp.MustCompile("(?m)^Device Minor:\\s+([0-9]+)$").FindSubmatch(info)
		if len(model) != 2 || len(minor) != 2 {
			t.Fatal("missing NVIDIA identity")
		}
		expected, e := json.Marshal(string(model[1]))
		must(e)
		loader, e := os.ReadFile(root + "/platforms/web/qualification/consumer.js")
		must(e)
		runtime, _, ok := strings.Cut(string(loader), "async function run()")
		if !ok {
			t.Fatal("consumer runtime changed")
		}
		page := "<!doctype html><body><script>const mode='" + stage + "',expectedGPU=" + string(expected) + ";\n" + runtime + "</script><script type=module src='trial/run.js'></script>"
		must(os.WriteFile(d+"/index.html", []byte(page), 0600))
		timeout, cancel := context.WithTimeout(ctx, 60*time.Second)
		defer cancel()
		// Chromium cannot nest its sandbox here. Expose only this GPU, the
		// pinned browser and read-only inputs inside a fresh offline namespace.
		args := []string{"--unshare-all", "--die-with-parent", "--new-session",
			"--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
			"--ro-bind", "/etc/fonts", "/etc/fonts", "--ro-bind", "/etc/ld.so.cache", "/etc/ld.so.cache",
			"--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--ro-bind", "/sys", "/sys",
			"--ro-bind", d + "/chrome-headless-shell-linux64", "/browser", "--ro-bind", src, "/trial", "--chdir", "/tmp"}
		for _, dev := range []string{render, "/dev/dri/" + filepath.Base(cards[0]), "/dev/nvidia" + string(minor[1]), "/dev/nvidiactl", "/dev/nvidia-uvm", "/dev/nvidia-modeset"} {
			args = append(args, "--dev-bind", dev, dev)
		}
		if strings.HasPrefix(stage, "view") || strings.HasPrefix(stage, "probe-") {
			capture := d + "/capture"
			if strings.HasPrefix(stage, "probe-") {
				capture = d + "/" + stage
			}
			must(os.MkdirAll(capture, 0755))
			app := "/showcase"
			if strings.HasSuffix(stage, "-land") {
				app = "/land"
			}
			if strings.HasSuffix(stage, "-orbit") {
				app = "/orbit"
			}
			args = append(args, "--ro-bind", node, "/node", "--ro-bind", d+app+".mjs", app+".mjs",
				"--ro-bind", d+app+".wasm", app+".wasm", "--bind", capture, "/capture")
			if stage != "view-vulkan" {
				args = append(args, "--ro-bind", "/opt/google/chrome", "/chrome")
			}
			if strings.HasPrefix(stage, "probe-wayland-") {
				display := os.Getenv("WAYLAND_DISPLAY")
				if !regexp.MustCompile("^wayland-[0-9]+$").MatchString(display) {
					t.Fatal("expected a local Wayland display")
				}
				socket := filepath.Join(os.Getenv("XDG_RUNTIME_DIR"), display)
				info, err := os.Stat(socket)
				must(err)
				if info.Mode()&os.ModeSocket == 0 {
					t.Fatal("expected a Wayland socket")
				}
				args = append(args, "--perms", "0700", "--dir", "/run/user/trial",
					"--ro-bind", socket, "/run/user/trial/wayland-0",
					"--setenv", "XDG_RUNTIME_DIR", "/run/user/trial",
					"--setenv", "WAYLAND_DISPLAY", "wayland-0",
					"--setenv", "XDG_SESSION_TYPE", "wayland", "--")
			} else if strings.HasPrefix(stage, "probe-") && stage != "probe-headless" {
				args = append(args, "--symlink", "usr/bin", "/bin", "--dir", "/var/lib/xkb",
					"--ro-bind", "/etc/alternatives/awk", "/etc/alternatives/awk",
					"--", "/usr/bin/xvfb-run", "-e", "/dev/stderr", "-s", "-screen 0 1600x1200x24")
			} else {
				args = append(args, "--")
			}
			args = append(args, "/node", "/trial/check.mjs", stage, string(model[1]))
			cmd := exec.CommandContext(timeout, "bwrap", args...)
			cmd.Env = []string{"HOME=/tmp", "PATH=/usr/bin:/bin", "LANG=C.UTF-8", "VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json"}
			cmd.Stdout = os.Stdout
			cmd.Stderr = os.Stderr
			must(cmd.Run())
			if stage == "probe-wayland-adapter" {
				return
			}
			checkCapture(t, capture+"/studio.png", strings.Replace(stage, "wayland-", "", 1), 1340, 820)
			if strings.HasSuffix(stage, "-motion") || app == "/orbit" || app == "/land" {
				checkCapture(t, capture+"/mobile.png", stage, 390, 1110)
			}
			if app == "/orbit" {
				checkOrbit(t, capture)
			}
			return
		}
		for _, file := range []string{"index.html", "swift.wasm", "draw.mjs", "draw.wasm", "single.mjs",
			"single.wasm", "browser.mjs", "browser.wasm", "one.rgba", "two.rgba", "hd.rgba", "uhd.rgba",
			"hd-motion.rgba", "uhd-motion.rgba"} {
			args = append(args, "--ro-bind-try", d+"/"+file, "/"+file)
		}
		args = append(args, "--", "/browser/chrome-headless-shell", "--no-sandbox", "--enable-logging=stderr",
			"--user-data-dir=/tmp/profile", "--allow-file-access-from-files", "--enable-unsafe-webgpu",
			"--enable-webgpu-developer-features", "--enable-features=Vulkan", "--use-angle=vulkan",
			"--ignore-gpu-blocklist", "--use-vulkan=native", "--disable-vulkan-surface",
			"--enable-dawn-features=allow_unsafe_apis", "file:///index.html")
		cmd := exec.CommandContext(timeout, "bwrap", args...)
		cmd.Env = []string{"HOME=/tmp", "PATH=/usr/bin:/bin", "LANG=C.UTF-8", "VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json"}
		cmd.Env = append(cmd.Env, "VK_LOADER_DEBUG=error,warn")
		pipe, e := cmd.StderrPipe()
		must(e)
		must(cmd.Start())
		scan := bufio.NewScanner(pipe)
		passed := false
		for scan.Scan() {
			line := scan.Text()
			t.Log(line)
			if strings.Contains(line, "TRIAL PASS") || strings.Contains(line, "TRIAL FAIL") {
				passed = strings.Contains(line, "TRIAL PASS")
				break
			}
		}
		cancel()
		_ = cmd.Wait()
		if !passed {
			t.Fatal("browser trial failed")
		}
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
	case "setup", "sdk":
		unpack := func(url, digest string) {
			a, e := acquire.Fetch(ctx, url, digest)
			must(e)
			defer a.Release()
			if strings.HasSuffix(url, "zip") {
				run(d, "unzip", "-qo", a.Path)
			} else {
				run(d, "tar", "-xf", a.Path)
			}
		}
		if stage == "sdk" {
			unpack("https://download.swift.org/swift-6.4.3-release/wasm-sdk/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE_wasm.artifactbundle.tar.gz", "5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12")
			return
		}
		unpack("https://storage.googleapis.com/webassembly/emscripten-releases-builds/linux/0c579737e35d4ae5609d3984dbda51ac113f7dff/wasm-binaries.tar.xz", "7f9040402eddaa48a673ba1d4268a83b3271222fe6534d7d579f8607e715ebd0")
		unpack("https://github.com/google/dawn/releases/download/v20261105.214757/emdawnwebgpu_pkg-v20261105.214757.zip", "a6295de2d97473924952f8d09888c08165d753d2ec118622c5303e4fc6d7de7b")
		unpack("https://storage.googleapis.com/chrome-for-testing-public/159.0.8154.59/linux64/chrome-headless-shell-linux64.zip", "175781202ddace36fc99c5f7ea3d610bb43a6e0bebe318ac61fd4480b0d3f693")
		must(skia.LinuxGN.Install(ctx, d+"/gn"))
		must(skia.LinuxNinja.Install(ctx, d+"/ninja"))
		must(os.Symlink("install", d+"/upstream"))
		must(skia.StageSource(ctx, "8545bf8ac90e133321053bad6cce3f8c33788984", []string{"third_party/externals/freetype", "third_party/externals/icu", "third_party/externals/harfbuzz", "third_party/externals/zlib", "third_party/externals/libpng"}, sk))
		run(d, em+"/em++", "--version")
		run(sk, "patch", "--batch", "--fuzz=0", "-p1", "-i", src+"/emdawn.patch")
	case "skia":
		args := `target_cpu="wasm" is_canvaskit=true is_debug=false is_official_build=true is_trivial_abi=true
 skia_emsdk_dir="` + d + `" skia_enable_graphite=true skia_use_dawn=true skia_use_webgpu=true skia_enable_ganesh=false
 skia_use_gl=false skia_use_vulkan=false skia_use_fontconfig=false skia_enable_pdf=false
 skia_use_freetype=true skia_use_system_freetype2=false skia_use_freetype_woff2=false
 skia_use_icu=true skia_use_system_icu=false skia_use_harfbuzz=true skia_use_system_harfbuzz=false
 skia_enable_skshaper=true skia_use_system_zlib=false skia_use_dng_sdk=false skia_use_expat=false
 skia_use_system_libpng=false skia_use_libpng_decode=false skia_use_libpng_encode=false skia_use_libjpeg_turbo_decode=false
 skia_use_libjpeg_turbo_encode=false skia_use_libwebp_decode=false skia_use_libwebp_encode=false
 skia_use_piex=false skia_use_wuffs=false
 extra_cflags=["-sSUPPORT_LONGJMP=wasm","-I` + port + `/webgpu/include","-I` + port + `/webgpu_cpp/include"]`
		run(sk, d+"/gn", "gen", "out", "--args="+args)
		run(sk, d+"/ninja", "-C", "out", "-j12", "skia", "skshaper")
	default:
		t.Fatal(stage)
	}
}
