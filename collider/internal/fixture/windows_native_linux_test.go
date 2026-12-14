package fixture

import (
	"archive/zip"
	"crypto/sha256"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/modules"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
	"github.com/nucleus-os/nucleus/collider/internal/windispatch"
)

func TestWindowsNative(t *testing.T) {
	if os.Getenv("NUCLEUS_WINDOWS_NATIVE") != "1" {
		t.Skip("local Windows Graphite experiment")
	}
	root := windowsRoot(t)
	source := root + "/native-dxc-" + windowsSkiaPin
	combined := os.Getenv("NUCLEUS_WINDOWS_COMBINED") == "1"
	fixture, err := filepath.Abs("testdata/windows/graphics")
	if err != nil {
		t.Fatal(err)
	}
	tools := root + "/native-tools"
	t.Run("Tools", func(t *testing.T) {
		for _, tool := range []acquire.Tool{skia.LinuxGN, skia.LinuxNinja} {
			if err := tool.Install(t.Context(), tools+"/"+tool.Member); err != nil {
				t.Fatal(err)
			}
		}
	})
	if t.Failed() {
		return
	}
	t.Run("Acquire", func(t *testing.T) {
		if err := skia.StageSource(t.Context(), windowsSkiaPin, []string{
			"third_party/externals/dawn",
			"third_party/externals/abseil-cpp",
			"third_party/externals/webgpu-headers",
			"third_party/externals/jinja2",
			"third_party/externals/markupsafe",
			"third_party/externals/egl-registry",
			"third_party/externals/glslang",
			"third_party/externals/opengl-registry",
			"third_party/externals/spirv-headers",
			"third_party/externals/spirv-tools",
			"third_party/externals/vulkan-headers",
			"third_party/externals/vulkan-utility-libraries",
			"third_party/externals/swiftshader",
			"third_party/externals/vulkanmemoryallocator",
		}, source); err != nil {
			t.Fatal(err)
		}
		deps, err := os.ReadFile(source + "/DEPS")
		if err != nil || !strings.Contains(string(deps), "https://dawn.googlesource.com/dawn.git@"+windowsDawnPin) {
			t.Fatal("unexpected Dawn revision in Skia DEPS")
		}
		if err := os.WriteFile(source+"/third_party/externals/dawn/revision", []byte(windowsDawnPin), 0600); err != nil {
			t.Fatal(err)
		}
		for _, patch := range windowsGraphicsPatches {
			cmd := exec.CommandContext(t.Context(), "patch", "-p1", "--batch", "-i", fixture+"/"+patch)
			cmd.Dir = source
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("%v: %s", err, out)
			}
		}
	})
	if t.Failed() {
		return
	}
	t.Run("AcquireText", func(t *testing.T) {
		data, err := os.ReadFile(source + "/DEPS")
		if err != nil {
			t.Fatal(err)
		}
		deps, err := skia.ParseDEPS(data)
		if err != nil {
			t.Fatal(err)
		}
		count := 0
		for _, dep := range deps {
			if dep.Path == "third_party/externals/icu" || dep.Path == "third_party/externals/harfbuzz" {
				if err := acquire.ExportCommit(t.Context(), dep.Remote, dep.Commit, source+"/"+dep.Path); err != nil {
					t.Fatal(err)
				}
				count++
			}
		}
		if count != 2 {
			t.Fatal("missing pinned text dependencies")
		}
	})
	t.Run("DXC", func(t *testing.T) {
		lease, err := acquire.Fetch(t.Context(), "https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.10.2611/dxc_2026_11_26.zip", "c3a3a2ae487b80907671eb2b141749a875fe316f50de228d1bf20eb96374f113")
		if err != nil {
			t.Fatal(err)
		}
		defer lease.Release()
		archive, err := zip.OpenReader(lease.Path)
		if err != nil {
			t.Fatal(err)
		}
		defer archive.Close()
		if err := os.MkdirAll(root+"/target-dxc", 0700); err != nil {
			t.Fatal(err)
		}
		required := map[string]bool{"bin/x64/dxcompiler.dll": true, "bin/x64/dxil.dll": true}
		for _, entry := range archive.File {
			name := strings.ReplaceAll(entry.Name, "\\", "/")
			if !required[name] {
				continue
			}
			file, err := entry.Open()
			if err != nil {
				t.Fatal(err)
			}
			data, err := io.ReadAll(file)
			file.Close()
			if err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(root+"/target-dxc/"+filepath.Base(name), data, 0600); err != nil {
				t.Fatal(err)
			}
			delete(required, name)
		}
		if len(required) != 0 {
			t.Fatalf("missing DXC files: %v", required)
		}
	})
	build, flags := windowsBuild(t, root, fixture, combined)
	core := filepath.Join(root, "../../core/swift/Sources")
	bridge := core + "/NucleusSkiaGraphite/cxx"
	render := core + "/NucleusRenderer/render"
	presentation := core + "/NucleusRenderer/presentation"
	text := filepath.Join(core, "../../render-cxx/skia")
	rendering := core + "/NucleusTextRenderingBridge"
	workspace := filepath.Join(root, "../..")
	paths := map[string]string{}
	for _, module := range modules.Nucleus {
		paths[module.Name] = filepath.Join(workspace, module.Path)
	}
	ui := []string{"NucleusGraphics", "NucleusGeometry", "NucleusInput", "NucleusTime", "NucleusSynchronization",
		"NucleusAnimation", "NucleusComposition", "Tracy", "NucleusLayers", "NucleusUI", "NucleusTextBackend",
		"NucleusRendering", "NucleusRenderModel", "NucleusRenderHost", "NucleusAppHostBundle", "NucleusWindowing", "NucleusPresentation"}
	sdk := root + "/ms/Windows Kits/10"
	path, err := exec.CommandContext(t.Context(), "swiftly", "run", "which", "swiftc").Output()
	if err != nil {
		t.Fatal(err)
	}
	swiftc := strings.TrimSpace(string(path))
	toolchain := filepath.Dir(filepath.Dir(swiftc))
	runWith := func(t *testing.T, product string, args ...string) {
		if err := os.MkdirAll(build, 0700); err != nil {
			t.Fatal(err)
		}
		sandbox := []string{"--unshare-all", "--die-with-parent", "--ro-bind", "/usr", "/usr",
			"--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
			"--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--ro-bind", root, root,
			"--ro-bind", root + "/crt/Include/10.0.26100.0/ucrt", sdk + "/Include/10.0.26100/ucrt",
			"--ro-bind", root + "/crt/Lib/10.0.26100.0/ucrt", sdk + "/Lib/10.0.26100/ucrt",
			"--bind", build, build, "--chdir", source, "--ro-bind", toolchain, toolchain, "--ro-bind", filepath.Dir(fixture), filepath.Dir(fixture),
			"--ro-bind", bridge, bridge, "--ro-bind", render, render, "--ro-bind", presentation, presentation,
			"--ro-bind", text, text, "--ro-bind", rendering, rendering}
		for _, name := range append(ui, "TracyBridge", "NucleusSecureMemoryC", "NucleusBlockingSynchronizationC") {
			dir := paths[name]
			sandbox = append(sandbox, "--ro-bind", dir, dir)
		}
		if product != "" {
			sandbox = append(sandbox, "--ro-bind", product, product)
		}
		cmd := exec.CommandContext(t.Context(), "bwrap", append(sandbox, args...)...)
		cmd.Env = []string{"PATH=" + tools + ":/usr/bin:/bin", "HOME=/tmp", "CMAKE_BUILD_PARALLEL_LEVEL=12", "PYTHONDONTWRITEBYTECODE=1"}
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatal(err)
		}
	}
	run := func(t *testing.T, args ...string) { runWith(t, "", args...) }
	if t.Failed() {
		return
	}
	t.Run("Build", func(t *testing.T) {
		product := dawnProduct(t, root, fixture)
		if err := os.MkdirAll(build, 0700); err != nil {
			t.Fatal(err)
		}
		// Overlay only the consumer GN file. The Dawn producer keeps Skia's
		// original action and the source export remains read-only.
		cmd := exec.CommandContext(t.Context(), "patch", "--batch", "-o", build+"/consumer.gn", source+"/third_party/dawn/BUILD.gn", fixture+"/skia-dawn-product.patch")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%v: %s", err, out)
		}
		for _, args := range [][]string{{"gn", "gen", dependencyOutput, "--fail-on-unused-args", "--args=" + flags}, {"ninja", "-C", dependencyOutput, "-j12", "skia", "skparagraph", "skshaper", "skunicode"}} {
			if err := windowsDependencyCommand(t.Context(), root, build, product, args...); err != nil {
				t.Fatal(err)
			}
		}
		if _, err := os.Stat(build + "/cmake_dawn"); !os.IsNotExist(err) {
			t.Fatal("Skia rebuilt Dawn")
		}
		version, err := os.ReadFile(product + "/gen/third_party/dawn/include/dawn/dawn_version.h")
		if err != nil {
			t.Fatal(err)
		}
		var bytes []string
		for i := 0; i < len(windowsDawnPin); i += 2 {
			bytes = append(bytes, "0x"+windowsDawnPin[i:i+2])
		}
		if !strings.Contains(string(version), "kDawnVersion = { "+strings.Join(bytes, ", ")+" }") {
			t.Fatal("generated Dawn version does not match the pinned source")
		}
		archives := []string{product + "/dawn_combined.lib"}
		for _, output := range windowsSkiaInputs(combined, "", "").Outputs {
			if strings.HasSuffix(output, ".lib") {
				archives = append(archives, build+"/"+output)
			}
		}
		for _, name := range archives {
			auditWindowsArchive(t, name)
		}
	})
	vc := root + "/ms/VC/Tools/MSVC/14.44.17.14"
	dawn := source + "/third_party/externals/dawn"
	if t.Failed() {
		return
	}
	// The complete view hierarchy imports Foundation and WinSDK. Check it
	// against desktop headers separately from the games partition probe.
	swift := []string{swiftc, "-target", "x86_64-unknown-windows-msvc", "-sdk", root + "/sdk", "-resource-dir", root + "/sdk/usr/lib/swift",
		"-module-cache-path", build + "/ui-cache", "-O", "-static-stdlib", "-parse-as-library",
		"-I", root + "/swift-games/Core", "-I", root + "/swift-games/Concurrency",
		"-I", root + "/sdk/usr/lib/swift_static/windows", "-I", build, "-static", "-swift-version", "6", "-package-name", "Nucleus", "-whole-module-optimization",
		"-I", paths["TracyBridge"] + "/include", "-Xcc", "-fmodule-map-file=" + paths["TracyBridge"] + "/include/TracyBridge.modulemap",
		"-Xcc", "-fmodule-map-file=" + fixture + "/UI.modulemap", "-I", paths["NucleusSecureMemoryC"] + "/include", "-I", rendering + "/include"}
	for _, dir := range []string{vc + "/include", root + "/crt/Include/10.0.26100.0/ucrt", sdk + "/Include/10.0.26100/shared", sdk + "/Include/10.0.26100/um", sdk + "/Include/10.0.26100/winrt"} {
		swift = append(swift, "-Xcc", "-isystem", "-Xcc", dir)
	}
	t.Run("UI", func(t *testing.T) {
		for _, name := range ui {
			t.Run(name, func(t *testing.T) {
				files, err := filepath.Glob(paths[name] + "/*.swift")
				if err != nil || len(files) == 0 {
					t.Fatal(name, err)
				}
				module := append(swift, "-module-name", name, "-emit-module", "-emit-module-path", build+"/"+name+".swiftmodule", "-emit-object", "-o", build+"/"+name+".obj")
				if name == "NucleusAppHostBundle" {
					module = append(module, "-enable-upcoming-feature", "InternalImportsByDefault")
				}
				if name == "NucleusTextBackend" {
					module = append(module, "-I", text+"/include", "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20", "-Xcc", "-I"+toolchain+"/include")
				}
				run(t, append(module, files...)...)
			})
			if t.Failed() {
				return
			}
		}
	})
	t.Run("Compile", func(t *testing.T) {
		dispatch := windowsDispatch(t, windispatch.Games)
		runWith(t, dispatch, toolchain+"/bin/clang-cl", "--target=x86_64-unknown-windows-msvc", "/c", "/O2", "/MD",
			"-imsvc", vc+"/include", "-imsvc", sdk+"/Include/10.0.26100/ucrt",
			"-imsvc", sdk+"/Include/10.0.26100/um", "-imsvc", sdk+"/Include/10.0.26100/shared",
			"/Ddispatch_STATIC", "/I"+dispatch+"/include",
			"/Fo"+build+"/main-queue.obj", fixture+"/MainQueue.c")
		args := []string{toolchain + "/bin/clang-cl", "--target=x86_64-unknown-windows-msvc", "/c", "/std:c++20", "/MD", "/GR-", "/EHsc", "/O2", "/DNDEBUG", "/DNOMINMAX", "/DSK_GRAPHITE", "/DSK_DAWN", "/DSK_DAWN_HAS_D3D12", "/DSK_ENABLE_PRECOMPILE", "/DSK_DISABLE_TRACING", "/DSK_ENABLE_YUVA_PACKED_422", "/DSK_GAMMA_APPLY_TO_A8", "/DSK_ENABLE_AVX512_OPTS", "/I" + source, "/I" + dawn + "/include", "/I" + dawnProduct(t, root, fixture) + "/" + dawnHeaders, "-imsvc", vc + "/include"}
		if combined {
			args = append(args, "/DSK_VULKAN", "/DSK_USE_INTERNAL_VULKAN_HEADERS")
		}
		for _, dir := range []string{"ucrt", "um", "shared", "winrt"} {
			args = append(args, "-imsvc", sdk+"/Include/10.0.26100/"+dir)
		}
		for _, stage := range []struct{ name, profile string }{{"vertex", "vs_6_0"}, {"pixel", "ps_6_0"}} {
			tools := root + "/dxc-1.10.2611/bin/"
			out := build + "/" + stage.name
			run(t, tools+"dxc", "-WX", "-O3", "-T", stage.profile, "-E", stage.name, "-Fo", out+".dxil", "-Fh", out+".h", "-Vn", stage.name+"DXIL", fixture+"/../Triangle.hlsl")
			run(t, tools+"dxv", out+".dxil")
		}
		args = append(args, "/I"+bridge+"/include", "/I"+bridge, "/I"+toolchain+"/include", "/Gy")
		args = append(args, "/I"+text+"/include", "/I"+rendering+"/include", "/I"+source+"/third_party/externals/icu/source/common", "/DU_STATIC_IMPLEMENTATION", "/DU_NOEXCEPT=")
		run(t, append(args, "/Fo"+build+"/registry.obj", text+"/TextRegistry.cpp")...)
		run(t, append(args, "/Fo"+build+"/text.obj", text+"/skia_text_backend.cpp")...)
		run(t, append(args, "/Fo"+build+"/rendering.obj", rendering+"/TextRenderingBridge.cpp")...)
		run(t, append(args, "/Fo"+build+"/drawing.obj", bridge+"/Drawing.cpp")...)
		run(t, append(args, "/I"+build, "/Fo"+build+"/native.obj", fixture+"/Native.cpp")...)
		run(t, append(args, "/Fo"+build+"/graphite.obj", fixture+"/Graphite.cpp")...)
		tracy := paths["TracyBridge"]
		for _, unit := range []string{"TraceBridge", "SystemTraceMarkers"} {
			run(t, append(args, "/I"+tracy+"/include", "/Fo"+build+"/"+unit+".obj", tracy+"/"+unit+".cpp")...)
		}
		for _, name := range []string{"NucleusSecureMemoryC", "NucleusBlockingSynchronizationC"} {
			run(t, toolchain+"/bin/clang-cl", "--target=x86_64-unknown-windows-msvc", "/c", "/O2", "/MD",
				"-imsvc", vc+"/include", "-imsvc", sdk+"/Include/10.0.26100/ucrt",
				"-imsvc", sdk+"/Include/10.0.26100/um", "-imsvc", sdk+"/Include/10.0.26100/shared",
				"/I"+paths[name]+"/include", "/Fo"+build+"/"+name+".obj", paths[name]+"/"+name+".c")
		}
	})
	t.Run("Swift", func(t *testing.T) {
		files := []string{fixture + "/Launch.swift"}
		for _, name := range []string{
			"PaintRasterizer", "PaintImageDependencies", "ContentRange", "TextureRegistry",
			"TextureProducer", "Renderer", "Backdrop", "FrameTexturePass", "ImageResidencyLedger",
			"BlockingSynchronization", "ImageDecodeQueue", "ImageResourceManager",
			"FrameDamage", "OutputAccumulator", "OutputPresentationLedger",
		} {
			files = append(files, render+"/"+name+".swift")
		}
		for _, name := range []string{
			"PresentationWalk", "PresentationGeometry", "LayerGeometry", "PresentationFootprint", "PlanEmit",
			"FramePlan", "ComposeHelpers", "RenderFrameInputs", "PresentationScene", "FrameSampling",
			"PresentationDamage", "RenderTargetAssembly",
		} {
			files = append(files, presentation+"/"+name+".swift")
		}
		args := append(swift, "-I", fixture, "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20",
			"-Xcc", "-I"+toolchain+"/include", "-Xcc", "-I"+bridge+"/include", "-Xcc", "-fmodule-map-file="+bridge+"/include/NucleusSkiaGraphiteBridge.modulemap",
			"-I", text+"/include", "-enable-upcoming-feature", "InternalImportsByDefault",
			"-emit-object", "-o", build+"/launch.obj")
		run(t, append(args, files...)...)
	})
	exe := build + "/app/d3d12.exe"
	if t.Failed() {
		return
	}
	t.Run("Link", func(t *testing.T) {
		dispatchBuild := windowsDispatch(t, windispatch.Games)
		if err := os.MkdirAll(filepath.Dir(exe), 0700); err != nil {
			t.Fatal(err)
		}
		objects := []string{"/libpath:" + root + "/sdk/usr/lib/swift_static/windows/x86_64", build + "/TraceBridge.obj", build + "/SystemTraceMarkers.obj", build + "/NucleusSecureMemoryC.obj", build + "/NucleusBlockingSynchronizationC.obj"}
		for _, name := range ui {
			objects = append(objects, build+"/"+name+".obj")
		}
		link := []string{"lld-link-21", "/Brepro", "/map:" + build + "/app/d3d12.map", "/noimplib", "/delayload:d3d12.dll", "/delayload:dxgi.dll", "/out:" + exe, "/subsystem:console", "/opt:ref", "/libpath:" + vc + "/lib/x64", "/libpath:" + sdk + "/Lib/10.0.26100/um/x64", "/libpath:" + sdk + "/Lib/10.0.26100/ucrt/x64", build + "/launch.obj", build + "/main-queue.obj", root + "/sdk/usr/lib/swift/windows/x86_64/swiftrtT.obj", root + "/swift-games/Core/swiftCore.lib", root + "/swift-games/Concurrency/swift_Concurrency.lib",
			dispatchBuild + "/lib/dispatch.lib", dispatchBuild + "/lib/BlocksRuntime.lib", "mincore.lib", "ws2_32.lib",
			"/nodefaultlib:libswiftCore.lib", "/nodefaultlib:libswift_Concurrency.lib", "/nodefaultlib:libswiftCxx.lib", "/nodefaultlib:libswiftCxxStdlib.lib",
			build + "/registry.obj", build + "/text.obj", build + "/rendering.obj", build + "/skparagraph.lib", build + "/skshaper.lib", build + "/skunicode_core.lib", build + "/skunicode_icu.lib",
			build + "/drawing.obj", build + "/native.obj", build + "/graphite.obj", build + "/skia.lib", build + "/skcms.lib", dawnProduct(t, root, fixture) + "/dawn_combined.lib", "kernel32.lib", "user32.lib", "gdi32.lib", "dwrite.lib", "ole32.lib", "advapi32.lib", "onecore.lib", "dxgi.lib", "d3d12.lib", "dxguid.lib", "delayimp.lib"}
		runWith(t, dispatchBuild, append(link, objects...)...)
	})
	if t.Failed() {
		return
	}
	t.Run("Execute", func(t *testing.T) {
		image, err := os.ReadFile(exe)
		if err != nil {
			t.Fatal(err)
		}
		t.Logf("PE SHA-256 %x", sha256.Sum256(image))
		font := source + "/resources/fonts/Roboto-Regular.ttf"
		files := []string{font, build + "/icudtl.dat", root + "/target-dxc/dxil.dll", root + "/target-dxc/dxcompiler.dll"}
		t.Run("D3D12", func(t *testing.T) {
			runProtonArgs(t, exe, root+"/runtime", 0, "Graphite D3D12 complete", []string{"d3d12"}, files...)
		})
		t.Run("MissingICU", func(t *testing.T) {
			runProtonArgs(t, exe, root+"/runtime", 1, "SkIcuLoader: datafile missing", []string{"d3d12"}, font, files[2], files[3])
		})
		t.Run("Unknown", func(t *testing.T) {
			runProtonArgs(t, exe, root+"/runtime", 2, "Unknown graphics request", []string{"unknown"}, files...)
		})
		t.Run("MissingCompiler", func(t *testing.T) {
			runProtonArgs(t, exe, root+"/runtime", 2, "D3D12 requires the packaged DXC libraries", []string{"d3d12"}, font)
		})
		t.Run("Automatic", func(t *testing.T) {
			if combined {
				runProtonArgs(t, exe, root+"/runtime", 0, "Graphite Vulkan complete", []string{"auto"}, font)
			} else {
				runProtonArgs(t, exe, root+"/runtime", 2, "Unavailable graphics request", []string{"auto"}, font)
			}
		})
		t.Run("Preference", func(t *testing.T) {
			want := "Graphite D3D12 complete"
			if combined {
				want = "Graphite Vulkan complete"
			}
			runProtonArgs(t, exe, root+"/runtime", 0, want, []string{"auto", "vulkan"}, files...)
		})
		t.Run("Vulkan", func(t *testing.T) {
			if combined {
				runProtonArgs(t, exe, root+"/runtime", 0, "Graphite Vulkan complete", []string{"vulkan"}, font)
			} else {
				runProtonArgs(t, exe, root+"/runtime", 2, "Unavailable graphics request", []string{"vulkan"})
			}
		})
	})
}

func auditWindowsArchive(t *testing.T, name string) {
	t.Helper()
	out, err := exec.CommandContext(t.Context(), "llvm-readobj-21", "--file-headers", "--coff-directives", name).Output()
	if err != nil {
		t.Fatal(err)
	}
	directives := strings.ToLower(string(out))
	count := strings.Count(directives, "file: ")
	if strings.Count(directives, "timedatestamp: 1970-01-01 00:00:00 (0x0)") != count {
		t.Fatalf("%s contains wall-clock COFF timestamps", name)
	}
	if count == 0 || strings.Count(directives, "format: coff-x86-64") != count ||
		strings.Count(directives, "defaultlib:msvcrt.lib") != count ||
		strings.Contains(directives, "libcmt") || strings.Contains(directives, "libcpmt") {
		t.Fatalf("%s must contain only Windows x64 DLL CRT objects", name)
	}
	t.Logf("%s: %d x64 /MD objects", filepath.Base(name), count)
}
