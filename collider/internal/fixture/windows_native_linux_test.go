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
	"github.com/nucleus-os/nucleus/collider/internal/skia"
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
	sdk := root + "/ms/Windows Kits/10"
	path, err := exec.CommandContext(t.Context(), "swiftly", "run", "which", "swiftc").Output()
	if err != nil {
		t.Fatal(err)
	}
	swiftc := strings.TrimSpace(string(path))
	toolchain := filepath.Dir(filepath.Dir(swiftc))
	runSandbox := func(t *testing.T, dependencies bool, args ...string) {
		if err := os.MkdirAll(build, 0700); err != nil {
			t.Fatal(err)
		}
		mount, output, cwd := root, build, source
		if dependencies {
			// Dawn embeds paths to generated files. Give independent Ninja
			// directories the same paths inside their private namespaces.
			mount, output = dependencyRoot, dependencyOutput
			cwd = mount + "/" + filepath.Base(source)
		}
		kit := mount + "/ms/Windows Kits/10"
		sandbox := []string{"--unshare-all", "--die-with-parent", "--ro-bind", "/usr", "/usr",
			"--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
			"--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--ro-bind", root, mount,
			"--ro-bind", root + "/crt/Include/10.0.26100.0/ucrt", kit + "/Include/10.0.26100/ucrt",
			"--ro-bind", root + "/crt/Lib/10.0.26100.0/ucrt", kit + "/Lib/10.0.26100/ucrt",
			"--bind", build, output, "--chdir", cwd}
		if !dependencies {
			sandbox = append(sandbox, "--ro-bind", toolchain, toolchain, "--ro-bind", filepath.Dir(fixture), filepath.Dir(fixture))
		}
		cmd := exec.CommandContext(t.Context(), "bwrap", append(sandbox, args...)...)
		cmd.Env = []string{"PATH=" + mount + "/native-tools:/usr/bin:/bin", "HOME=/tmp", "CMAKE_BUILD_PARALLEL_LEVEL=12", "PYTHONDONTWRITEBYTECODE=1"}
		if dependencies {
			cmd.Env = append(cmd.Env, dependencyCompilerEnv)
		}
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatal(err)
		}
	}
	if t.Failed() {
		return
	}
	t.Run("Build", func(t *testing.T) {
		for _, patch := range windowsGraphicsPatches {
			cmd := exec.CommandContext(t.Context(), "patch", "--dry-run", "--force", "-R", "-p1", "-i", fixture+"/"+patch)
			cmd.Dir = source
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("restage graphics dependencies with Acquire before building: %v\n%s", err, out)
			}
		}
		runSandbox(t, true, "gn", "gen", dependencyOutput, "--fail-on-unused-args", "--args="+flags)
		// GN declares the combined library as the action output. Finish the
		// generated header copies before Ninja checks Skia's include timestamps.
		for _, target := range []string{"dawn_combined.lib", "skia"} {
			runSandbox(t, true, "ninja", "-d", "explain", "-C", dependencyOutput, "-j12", target)
		}
		version, err := os.ReadFile(build + "/gen/third_party/dawn/include/dawn/dawn_version.h")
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
		for _, name := range []string{"skia.lib", "skcms.lib", "dawn_combined.lib"} {
			out, err := exec.CommandContext(t.Context(), "llvm-readobj-21", "--file-headers", "--coff-directives", build+"/"+name).Output()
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
			t.Logf("%s: %d x64 /MD objects", name, count)
		}
	})
	run := func(t *testing.T, args ...string) { runSandbox(t, false, args...) }
	vc := root + "/ms/VC/Tools/MSVC/14.44.17.14"
	dawn := source + "/third_party/externals/dawn"
	if t.Failed() {
		return
	}
	t.Run("Compile", func(t *testing.T) {
		args := []string{"/usr/lib/llvm-21/bin/clang-cl", "--target=x86_64-unknown-windows-msvc", "/c", "/std:c++20", "/MD", "/GR-", "/EHs-c-", "/O2", "/DNDEBUG", "/D_HAS_EXCEPTIONS=0", "/DNOMINMAX", "/DSK_GRAPHITE", "/DSK_DAWN", "/DSK_DAWN_HAS_D3D12", "/DSK_ENABLE_PRECOMPILE", "/DSK_DISABLE_TRACING", "/DSK_ENABLE_YUVA_PACKED_422", "/DSK_GAMMA_APPLY_TO_A8", "/DSK_ENABLE_AVX512_OPTS", "/I" + source, "/I" + dawn + "/include", "/I" + build + "/gen/third_party/dawn/include", "-imsvc", vc + "/include"}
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
		run(t, append(args, "/I"+build, "/Fo"+build+"/native.obj", fixture+"/Native.cpp")...)
		run(t, append(args, "/Fo"+build+"/graphite.obj", fixture+"/Graphite.cpp")...)
		swift := []string{swiftc, "-target", "x86_64-unknown-windows-msvc", "-sdk", root + "/sdk", "-resource-dir", root + "/sdk/usr/lib/swift",
			"-module-cache-path", build + "/cache", "-O", "-static-stdlib", "-parse-as-library", "-Xcc", "-DWINAPI_FAMILY=WINAPI_FAMILY_GAMES",
			"-I", root + "/swift-games/Core", "-I", root + "/swift-games/Concurrency", "-Xfrontend", "-disable-implicit-string-processing-module-import",
			"-I", root + "/sdk/usr/lib/swift_static/windows", "-I", fixture, "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20"}
		for _, dir := range []string{vc + "/include", root + "/crt/Include/10.0.26100.0/ucrt", sdk + "/Include/10.0.26100/shared", sdk + "/Include/10.0.26100/um", sdk + "/Include/10.0.26100/winrt"} {
			swift = append(swift, "-Xcc", "-isystem", "-Xcc", dir)
		}
		run(t, append(swift, "-emit-object", fixture+"/Launch.swift", "-o", build+"/launch.obj")...)
	})
	exe := build + "/d3d12.exe"
	if t.Failed() {
		return
	}
	t.Run("Link", func(t *testing.T) {
		run(t, "lld-link-21", "/Brepro", "/noimplib", "/delayload:d3d12.dll", "/delayload:dxgi.dll", "/out:"+exe, "/subsystem:console", "/opt:ref", "/libpath:"+vc+"/lib/x64", "/libpath:"+sdk+"/Lib/10.0.26100/um/x64", "/libpath:"+sdk+"/Lib/10.0.26100/ucrt/x64", build+"/launch.obj", root+"/sdk/usr/lib/swift/windows/x86_64/swiftrtT.obj", root+"/swift-games/Core/swiftCore.lib", root+"/swift-games/Concurrency/swift_Concurrency.lib",
			root+"/dispatch-games/src/dispatch.lib", root+"/dispatch-games/src/BlocksRuntime/BlocksRuntime.lib", "mincore.lib", "ws2_32.lib",
			"/nodefaultlib:libswiftCore.lib", "/nodefaultlib:libswift_Concurrency.lib", "/nodefaultlib:libswiftCRT.lib", "/nodefaultlib:libswiftCxx.lib", "/nodefaultlib:libswiftCxxStdlib.lib",
			build+"/native.obj", build+"/graphite.obj", build+"/skia.lib", build+"/skcms.lib", build+"/dawn_combined.lib", "kernel32.lib", "user32.lib", "gdi32.lib", "dwrite.lib", "ole32.lib", "advapi32.lib", "onecore.lib", "dxgi.lib", "d3d12.lib", "dxguid.lib", "delayimp.lib")
	})
	if t.Failed() {
		return
	}
	t.Run("Execute", func(t *testing.T) {
		if os.Getenv("NUCLEUS_PROTON_DIR") == "" {
			t.Fatal("provide Proton for execution or select only the build steps")
		}
		image, err := os.ReadFile(exe)
		if err != nil {
			t.Fatal(err)
		}
		t.Logf("PE SHA-256 %x", sha256.Sum256(image))
		font := source + "/resources/fonts/Roboto-Regular.ttf"
		files := []string{font, root + "/target-dxc/dxil.dll", root + "/target-dxc/dxcompiler.dll"}
		t.Run("D3D12", func(t *testing.T) {
			runProtonArgs(t, exe, root+"/runtime", 0, "Graphite D3D12 complete", []string{"d3d12"}, files...)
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
