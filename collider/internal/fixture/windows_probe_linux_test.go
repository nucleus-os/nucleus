package fixture

import (
	"bytes"
	"context"
	"crypto/sha256"
	"debug/pe"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"
)

func windowsProbeInputs(root, target string) ([]string, []string, []string) {
	includes := []string{"ms/VC/Tools/MSVC/14.44.17.14/include", "crt/Include/10.0.26100.0/ucrt",
		"ms/Windows Kits/10/Include/10.0.26100/shared", "ms/Windows Kits/10/Include/10.0.26100/um",
		"ms/Windows Kits/10/Include/10.0.26100/winrt"}
	paths := []string{"/libpath:" + root + "/ms/VC/Tools/MSVC/14.44.17.14/lib/x64",
		"/libpath:" + root + "/crt/Lib/10.0.26100.0/ucrt/x64",
		"/libpath:" + root + "/ms/Windows Kits/10/Lib/10.0.26100/um/x64", "kernel32.lib"}
	clang := []string{"--target=" + target, "/c", "/MD", "/std:c++20", "/EHsc", "/X"}
	for _, inc := range includes {
		clang = append(clang, "/I"+root+"/"+inc)
	}
	return includes, paths, clang
}

// Opt in explicitly. These experiments probe local tools outside the product graph.
func TestWindowsProbe(t *testing.T) {
	if os.Getenv("NUCLEUS_WINDOWS_PROBE") != "1" {
		t.Skip("local Windows toolchain experiment")
	}
	const target = "x86_64-unknown-windows-msvc"
	src, err := filepath.Abs("testdata/windows")
	if err != nil {
		t.Fatal(err)
	}
	root := windowsRoot(t)
	run := func(t *testing.T, dir, tool string, args ...string) []byte {
		t.Helper()
		limit := time.Minute
		if tool == "cmake" && slices.Contains(args, "swift_Concurrency") {
			limit = 8 * time.Minute
		}
		ctx, cancel := context.WithTimeout(t.Context(), limit)
		defer cancel()
		cmd := exec.CommandContext(ctx, tool, args...)
		if tool == "cmake" && (dir == root || strings.HasPrefix(dir, root+"/")) {
			// The source runtime uses Swiftly's host compiler and only local SDK inputs.
			sandbox := []string{"--unshare-all", "--die-with-parent", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp", "--bind", root, root, "--chdir", dir, tool}
			cmd = exec.CommandContext(ctx, "bwrap", append(sandbox, args...)...)
			cmd.Env = append(os.Environ(), "CLANG_MODULE_CACHE_PATH="+root+"/module-cache")
		}
		cmd.Dir = dir
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("%s %v: %v\n%s", tool, args, err, out)
		}
		if len(out) > 0 {
			t.Logf("%s", out)
		}
		return out
	}
	includes, paths, clang := windowsProbeInputs(root, target)
	skia := root + "/native-dxc-" + windowsSkiaPin
	dawn := skia + "/third_party/externals/dawn"
	generateDawn := func(t *testing.T, dir string) {
		// Exported headers lack a .git directory. Keep the enclosing worktree's revision out.
		if err := os.WriteFile(dir+"/dawn-revision", []byte(windowsDawnPin), 0600); err != nil {
			t.Fatal(err)
		}
		run(t, dir, "python3", "-B", dawn+"/generator/dawn_version_generator.py", "gen",
			"--dawn-dir", dawn, "--version-file", dir+"/dawn-revision", "--version-json", dawn+"/src/dawn/dawn_version.json",
			"--template-dir", dawn+"/generator/templates", "--output-dir", dir)
		run(t, dir, "python3", "-B", dawn+"/generator/dawn_json_generator.py",
			"--template-dir", dawn+"/generator/templates", "--dawn-json", dawn+"/src/dawn/dawn.json",
			"--targets", "headers,cpp_headers,proc", "--output-dir", dir)
	}
	buildDawnProc := func(t *testing.T, dir string) {
		flags := fmt.Sprintf(`target_os="win" target_cpu="x64" is_debug=false clang_win="/usr/lib/llvm-21" clang_win_version="21" win_sdk="%s/ms/Windows Kits/10" win_sdk_version="10.0.26100" win_vc="%s/ms/VC" win_toolchain_version="14.44.17.14" dawn_enable_d3d12=true dawn_enable_vulkan=false dawn_msvc_runtime_library="MultiThreadedDLL"`, root, root)
		run(t, skia, root+"/native-tools/gn", "gen", dir, "--root="+skia, "--dotfile="+src+"/graphics/dawn.gn", "--args="+flags)
		run(t, dir, "python3", "-B", src+"/graphics/proc/check.py", skia)
	}
	t.Run("DawnAction", func(t *testing.T) {
		if os.Getenv("NUCLEUS_WINDOWS_GRAPHITE") != "1" {
			t.Skip("opt in to the pinned Dawn build check")
		}
		dir := t.TempDir()
		generateDawn(t, dir)
		buildDawnProc(t, dir)
		exe := dir + "/proc-build/proc_control.exe"
		out := run(t, dir, "llvm-readobj-21", "--coff-imports", exe)
		if !bytes.Contains(bytes.ToLower(out), []byte("msvcp140.dll")) {
			t.Fatal("expected the dynamic MSVC C++ runtime")
		}
		runProton(t, exe, root+"/runtime", 0, "Dawn procedure dispatch ok")
	})
	t.Run("GraphiteHeaders", func(t *testing.T) {
		if os.Getenv("NUCLEUS_WINDOWS_GRAPHITE") != "1" {
			t.Skip("opt in to the pinned Graphite and Dawn compile check")
		}
		dir := t.TempDir()
		generateDawn(t, dir)
		flags := append(clang, "/I"+skia, "/I"+dawn+"/include", "/I"+dir+"/include",
			"/DSK_GRAPHITE", "/DSK_DAWN", "/GR-")
		bridge := filepath.Join(root, "../../core/swift/Sources/NucleusSkiaGraphite/cxx")
		path, err := exec.CommandContext(t.Context(), "swiftly", "run", "which", "swiftc").Output()
		if err != nil {
			t.Fatal(err)
		}
		usr := filepath.Dir(filepath.Dir(strings.TrimSpace(string(path))))
		run(t, dir, usr+"/bin/clang-cl", append(flags, "/I"+bridge, "/I"+bridge+"/include",
			"/I"+usr+"/include", "/Fographite.obj", src+"/graphics/Graphite.cpp")...)
		t.Run("Backend", func(t *testing.T) {
			sources, err := filepath.Glob(skia + "/src/gpu/graphite/dawn/*.cpp")
			if err != nil || len(sources) != 15 {
				t.Fatalf("expected all 15 backend files at the pinned revision, found %d: %v", len(sources), err)
			}
			compile := append(flags, "/EHs-c-", "/D_HAS_EXCEPTIONS=0", "/DNDEBUG", "/DSK_DAWN_HAS_D3D12", "/DSK_BUILD_FOR_WIN", "/DSK_ENABLE_PRECOMPILE", "/O2")
			run(t, dir, "/usr/lib/llvm-21/bin/clang-cl", append(compile, sources...)...)
			archive := []string{"/out:graphite-dawn.lib"}
			for _, source := range sources {
				archive = append(archive, strings.TrimSuffix(filepath.Base(source), ".cpp")+".obj")
			}
			run(t, dir, "llvm-lib-21", archive...)
			run(t, dir, "llvm-ar-21", "t", "graphite-dawn.lib")
			buildDawnProc(t, dir)
			symbols := func(mode, lib string) map[string]bool {
				cmd := exec.CommandContext(t.Context(), "llvm-nm-21", mode, "--format=just-symbols", lib)
				cmd.Dir = dir
				out, err := cmd.CombinedOutput()
				if err != nil {
					t.Fatalf("inspect %s: %v\n%s", lib, err, out)
				}
				names := make(map[string]bool)
				for _, name := range strings.Fields(string(out)) {
					if strings.HasPrefix(name, "wgpu") || strings.HasPrefix(name, "__imp_wgpu") {
						names[name] = true
					}
				}
				return names
			}
			needed := symbols("--undefined-only", "graphite-dawn.lib")
			provided := symbols("--defined-only", "combined.lib")
			if len(needed) == 0 {
				t.Fatal("no WebGPU references in Graphite archive")
			}
			for name := range needed {
				if !provided[name] {
					t.Errorf("unresolved WebGPU symbol %s", name)
				}
			}
			t.Logf("Graphite requires %d distinct WebGPU symbols, Dawn supplies %d", len(needed), len(provided))
			if dest := os.Getenv("NUCLEUS_WINDOWS_ARTIFACTS"); dest != "" {
				output := filepath.Join(dest, "Graphite")
				if err := os.MkdirAll(output, 0700); err != nil {
					t.Fatal(err)
				}
				for _, lib := range []string{"graphite-dawn.lib", "combined.lib"} {
					data, err := os.ReadFile(filepath.Join(dir, lib))
					if err != nil {
						t.Fatal(err)
					}
					if err := os.WriteFile(filepath.Join(output, lib), data, 0600); err != nil {
						t.Fatal(err)
					}
				}
			}
		})
	})
	const define = "WINAPI_FAMILY=WINAPI_FAMILY_GAMES"
	compileDispatch := func(t *testing.T, desktop bool) (string, string) {
		dispatch, build := windowsDispatch(t)
		flags, shared := "/D"+define, "OFF"
		ld := "/manifest:no"
		for _, path := range paths[:3] {
			ld += " \"" + path + "\""
		}
		if desktop {
			build += "-desktop"
			flags, shared = "", "ON"
			// CMake asks for mixed-case names with a lower-case suffix.
			// Keep the Linux spelling fixes local to the DLL build.
			if err := os.MkdirAll(build, 0700); err != nil {
				t.Fatal(err)
			}
			for _, name := range []string{"AdvAPI32.lib", "ShLwApi.lib", "WinMM.lib"} {
				library := strings.TrimPrefix(paths[2], "/libpath:") + "/" + strings.ToLower(name)
				alias := filepath.Join(build, name)
				if existing, err := os.Readlink(alias); err == nil && existing == library {
					continue
				}
				if err := os.Symlink(library, alias); err != nil {
					t.Fatal(err)
				}
			}
			ld += " \"/libpath:" + build + "\""
		}
		for _, inc := range includes {
			flags += " -imsvc \"" + root + "/" + inc + "\""
		}
		run(t, root, "cmake", "-G", "Ninja", "-S", dispatch, "-B", build,
			"-DCMAKE_TRY_COMPILE_CONFIGURATION=Release",
			"-DCMAKE_SYSTEM_NAME=Windows", "-DCMAKE_SYSTEM_PROCESSOR=AMD64", "-DCMAKE_EXE_LINKER_FLAGS="+ld, "-DCMAKE_SHARED_LINKER_FLAGS="+ld,
			"-DCMAKE_C_COMPILER=clang-cl", "-DCMAKE_CXX_COMPILER=clang-cl", "-DCMAKE_C_COMPILER_TARGET="+target, "-DCMAKE_CXX_COMPILER_TARGET="+target,
			"-DCMAKE_AR=/usr/bin/llvm-lib-21", "-DCMAKE_RC_COMPILER=/usr/bin/llvm-rc-21", "-DCMAKE_MT=/usr/bin/llvm-mt-21",
			"-DCMAKE_C_FLAGS="+flags, "-DCMAKE_CXX_FLAGS="+flags, "-DCMAKE_BUILD_TYPE=Release",
			"-DBUILD_SHARED_LIBS="+shared, "-DBUILD_TESTING=OFF", "-DENABLE_SWIFT=OFF")
		run(t, root, "cmake", "--build", build, "--target", "dispatch", "BlocksRuntime", "--parallel", "2", "--", "-k", "0")
		return dispatch, build
	}
	desktopDispatch := func(t *testing.T) string {
		_, build := compileDispatch(t, true)
		dll := build + "/dispatch.dll"
		exports := func(file string) []string {
			out, err := exec.CommandContext(t.Context(), "llvm-readobj-21", "--coff-exports", file).CombinedOutput()
			if err != nil {
				t.Fatalf("inspect Dispatch exports: %v\n%s", err, out)
			}
			return regexp.MustCompile(`Ordinal: [0-9]+\s+Name: \S+`).FindAllString(string(out), -1)
		}
		want, got := exports(root+"/runtime/dispatch.dll"), exports(dll)
		if len(want) == 0 || !slices.Equal(want, got) {
			t.Fatalf("Dispatch export names or ordinals differ from SDK (%d vs %d)", len(got), len(want))
		}
		t.Logf("Desktop dispatch.dll %s matches %d SDK exports", windowsFileDigest(t, dll), len(got))
		return dll
	}
	t.Run("Games", func(t *testing.T) {
		if os.Getenv("NUCLEUS_GAMES_PROBE") != "1" {
			t.Skip("opt in to games-partition qualification")
		}
		cc := append(clang, "/D"+define)
		buildSwift := func(t *testing.T) {
			dispatch, dispatchBuild := windowsDispatch(t)
			swift := root + "/swift-swift-6.4.3-RELEASE"
			run(t, swift+"/Runtimes", "cmake", "-P", "Resync.cmake")
			build := root + "/swift-games"
			flags := "/D" + define
			swiftFlags := "-target " + target + " -sdk " + root + "/sdk -resource-dir " + root + "/sdk/usr/lib/swift -Xcc -D" + define
			swiftFlags += " -Xclang-linker --target=" + target + " -use-ld=lld"
			for _, inc := range includes {
				flags += " -imsvc \"" + root + "/" + inc + "\""
				swiftFlags += " -Xcc -isystem -Xcc \"" + root + "/" + inc + "\""
			}
			ld := "/manifest:no"
			for _, path := range paths[:3] {
				ld += " \"" + path + "\""
				swiftFlags += " -Xlinker \"" + path + "\""
			}
			run(t, root, "cmake", "-G", "Ninja", "-S", swift+"/Runtimes/Core", "-B", build,
				"-DCMAKE_TRY_COMPILE_CONFIGURATION=Release", "-DCMAKE_BUILD_TYPE=Release",
				"-DCMAKE_SYSTEM_NAME=Windows", "-DCMAKE_SYSTEM_PROCESSOR=AMD64", "-DCMAKE_EXE_LINKER_FLAGS="+ld,
				"-DCMAKE_C_COMPILER=clang-cl", "-DCMAKE_CXX_COMPILER=clang-cl", "-DCMAKE_C_COMPILER_TARGET="+target, "-DCMAKE_CXX_COMPILER_TARGET="+target,
				"-DCMAKE_AR=/usr/bin/llvm-lib-21", "-DCMAKE_RC_COMPILER=/usr/bin/llvm-rc-21", "-DCMAKE_MT=/usr/bin/llvm-mt-21",
				"-DCMAKE_C_FLAGS="+flags, "-DCMAKE_CXX_FLAGS="+flags, "-DCMAKE_Swift_COMPILER=swiftc",
				"-DCMAKE_Swift_COMPILER_TARGET="+target, "-DCMAKE_Swift_FLAGS="+swiftFlags,
				"-DCMAKE_FIND_PACKAGE_PREFER_CONFIG=ON", "-Ddispatch_DIR="+src,
				"-DGAMES_DISPATCH_BUILD="+dispatchBuild, "-DGAMES_DISPATCH_SOURCE="+dispatch,
				"-DBUILD_SHARED_LIBS=OFF", "-DSwiftCore_ENABLE_CONCURRENCY=ON")
			run(t, root, "cmake", "--build", build, "--parallel", "2", "--target", "swiftThreading", "swiftLLVMSupport",
				"swiftRuntimeCore", "swiftStdlibStubs", "--", "-k", "3")
		}
		t.Run("SwiftSource", buildSwift)
		auditArchives := func(t *testing.T, build string, libs ...string) {
			for _, lib := range libs {
				out, err := exec.CommandContext(t.Context(), "llvm-nm-21", "-u", build+lib).CombinedOutput()
				if err != nil || !bytes.Contains(out, []byte(" U ")) {
					t.Fatalf("cannot inspect %s: %v\n%s", lib, err, out)
				}
				for _, line := range bytes.Split(out, []byte("\n")) {
					fields := bytes.Fields(line)
					if len(fields) != 2 || string(fields[0]) != "U" {
						continue
					}
					name := string(bytes.TrimPrefix(fields[1], []byte("__imp_")))
					if slices.Contains(excludedGamesAPIs, name) || name == "GetProcAddress" || strings.HasPrefix(name, "LoadLibrary") {
						t.Errorf("%s references %s", lib, name)
					}
				}
			}
		}
		buildDispatch := func(t *testing.T) (string, string) {
			dispatch, build := compileDispatch(t, false)
			auditArchives(t, build, "/src/dispatch.lib", "/src/BlocksRuntime/BlocksRuntime.lib")
			return dispatch, build
		}
		t.Run("BuildDispatch", func(t *testing.T) { buildDispatch(t) })
		buildFull := func(t *testing.T) string {
			_, dispatchBuild := buildDispatch(t)
			buildSwift(t)
			run(t, root, "cmake", "--build", root+"/swift-games", "--parallel", "1", "--target", "swift_Concurrency")
			auditArchives(t, root+"/swift-games", "/Core/swiftCore.lib", "/Concurrency/swift_Concurrency.lib")
			return dispatchBuild
		}
		t.Run("FullSource", func(t *testing.T) { buildFull(t) })
		schedulingLink := func(t *testing.T, link []string) []string {
			link = append(link, "/Brepro")
			if dest := os.Getenv("NUCLEUS_WINDOWS_ARTIFACTS"); dest != "" {
				dir := filepath.Join(dest, filepath.Base(t.Name()))
				if err := os.MkdirAll(dir, 0700); err != nil {
					t.Fatal(err)
				}
				return append(link, "/map:"+filepath.Join(dir, "probe.map"))
			}
			return link
		}
		for _, control := range []string{"ThreadPool", "DispatchGroup", "DispatchMain"} {
			t.Run(control, func(t *testing.T) {
				dir := t.TempDir()
				source, marker := "WorkerControl.cpp", "32 callbacks completed"
				if control == "DispatchMain" {
					source, marker = "DispatchMain.cpp", "Main queue resumed"
				}
				args := append(cc, "/Fowork.obj")
				link := append(paths, "/subsystem:console", "/out:work.exe", "work.obj")
				if control != "ThreadPool" {
					dispatch, dispatchBuild := buildDispatch(t)
					args = append(args, "/DUSE_DISPATCH", "/Ddispatch_STATIC", "/I"+dispatch, "/I"+dispatch+"/src/BlocksRuntime")
					link = append(link, dispatchBuild+"/src/dispatch.lib", dispatchBuild+"/src/BlocksRuntime/BlocksRuntime.lib", "mincore.lib", "ws2_32.lib")
				}
				run(t, dir, "clang-cl", append(args, src+"/"+source)...)
				run(t, dir, "lld-link", schedulingLink(t, link)...)
				auditGamesImports(t, dir+"/work.exe", root+"/runtime")
				if !t.Failed() {
					runProton(t, dir+"/work.exe", root+"/runtime", 0, marker)
				}
			})
		}
		t.Run("Partition", func(t *testing.T) {
			dir := t.TempDir()
			run(t, dir, "clang-cl", append(clang, "/DDESKTOP_CONTROL", src+"/GamesPartition.cpp")...)
			run(t, dir, "clang-cl", append(cc, src+"/GamesPartition.cpp")...)
			cmd := exec.CommandContext(t.Context(), "clang-cl", append(cc, "/DDESKTOP_CONTROL", src+"/GamesPartition.cpp")...)
			cmd.Dir = dir
			out, err := cmd.CombinedOutput()
			if err == nil {
				t.Fatal("desktop-only declarations unexpectedly available")
			}
			for _, api := range excludedGamesAPIs {
				if !bytes.Contains(out, []byte("undeclared identifier '"+api+"'")) {
					t.Fatalf("expected diagnostic for %s: %v\n%s", api, err, out)
				}
			}
		})
		for name, source := range map[string]string{
			"Input": "main.swift", "Async": "GamesAsync.swift", "Foundation": "AsyncInput.swift",
			"WinSDK": "Window.swift", "Callback": "Callback.swift", "Static": "GamesCore.swift",
			"CoreBehavior": "CoreBehavior.swift",
			"CorePort":     "GamesCore.swift",
			"D3D12":        "D3D12.swift",
			"Scheduling":   "GamesScheduling.swift",
			"AsyncPort":    "GamesAsync.swift",
			"DispatchPort": "AsyncControl.swift",
			"StaticAsync":  "GamesAsync.swift",
		} {
			t.Run(name, func(t *testing.T) {
				dir := t.TempDir()
				args := []string{"-target", target, "-sdk", root + "/sdk", "-resource-dir", root + "/sdk/usr/lib/swift",
					"-module-cache-path", dir + "/cache", "-O", "-Xcc", "-D" + define}
				for _, inc := range includes {
					args = append(args, "-Xcc", "-isystem", "-Xcc", root+"/"+inc)
				}
				dispatchPort := name == "DispatchPort" || name == "Scheduling" || name == "AsyncPort"
				gpu := name == "D3D12"
				if gpu {
					if os.Getenv("NUCLEUS_WINDOWS_D3D12") != "1" {
						t.Skip("opt in to isolated D3D12 probe")
					}
					tools := root + "/dxc-1.10.2611/bin/"
					for _, stage := range []struct{ entry, profile string }{{"vertex", "vs_6_0"}, {"pixel", "ps_6_0"}} {
						run(t, dir, tools+"dxc", "-WX", "-O3", "-T", stage.profile, "-E", stage.entry,
							"-Fo", stage.entry+".dxil", "-Fh", stage.entry+".h", "-Vn", stage.entry+"DXIL", src+"/Triangle.hlsl")
						run(t, dir, tools+"dxv", stage.entry+".dxil")
					}
					// The Windows graphics adapter uses the desktop SDK. Swift retains the games partition.
					var cflags, ldflags string
					for _, inc := range includes {
						cflags += " -imsvc \"" + root + "/" + inc + "\""
					}
					for _, path := range paths[:3] {
						ldflags += " \"" + path + "\""
					}
					run(t, dir, "cmake", "-G", "Ninja", "-S", src+"/graphics", "-B", "graphics",
						"-DCMAKE_SYSTEM_NAME=Windows", "-DCMAKE_SYSTEM_PROCESSOR=AMD64",
						"-DCMAKE_TRY_COMPILE_CONFIGURATION=Release", "-DCMAKE_BUILD_TYPE=Release",
						"-DCMAKE_CXX_COMPILER=/usr/bin/clang-cl-21", "-DCMAKE_CXX_COMPILER_TARGET="+target,
						"-DCMAKE_AR=/usr/bin/llvm-lib-21", "-DCMAKE_LINKER=/usr/bin/lld-link-21",
						"-DCMAKE_MT=/usr/bin/llvm-mt-21", "-DCMAKE_RC_COMPILER=/usr/bin/llvm-rc-21",
						"-DCMAKE_CXX_FLAGS="+cflags, "-DCMAKE_EXE_LINKER_FLAGS="+ldflags)
					run(t, dir, "cmake", "--build", "graphics", "--parallel", "2", "--verbose")
					auditGamesImports(t, dir+"/graphics/control.exe", root+"/runtime")
					args = append(args, "-I", src, "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20")
				}
				port := name == "CorePort" || name == "CoreBehavior" || dispatchPort || gpu
				staticLink := name == "Static" || name == "StaticAsync" || port
				full := gpu || (port && os.Getenv("NUCLEUS_GAMES_SOURCE") == "1")
				core := root + "/swift-games/Core"
				concurrency := root + "/swift-games/Concurrency"
				var dispatchBuild string
				if full {
					dispatchBuild = buildFull(t)
					args = append(args, "-I", core, "-I", concurrency, "-Xfrontend", "-disable-implicit-string-processing-module-import")
				}
				if staticLink {
					args = append(args, "-static-stdlib", "-I", root+"/sdk/usr/lib/swift_static/windows")
				}
				if name == "Callback" {
					run(t, dir, "clang-cl", append(cc, "/DBUILD_PROBE", "/Focallback.obj", src+"/Callback.cpp")...)
					args = append(args, "-I", src, "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20")
				} else {
					moduleArgs := append([]string{}, args...)
					if staticLink {
						moduleArgs = append(moduleArgs, "-static")
					}
					run(t, dir, "swiftc", append(moduleArgs, "-parse-as-library", "-module-name", "NucleusInput",
						"-emit-module", "-emit-object", root+"/../../foundation/Sources/NucleusInput/PhysicalKey.swift", "-o", "input.obj")...)
				}
				if source != "main.swift" {
					args = append(args, "-parse-as-library")
				}
				if full {
					args = append(args, "-Xfrontend", "-Rmodule-loading")
				}
				trace := run(t, dir, "swiftc", append(args, "-I", ".", "-emit-object", src+"/"+source, "-o", "main.obj")...)
				if full {
					for _, module := range []string{core + "/Swift.swiftmodule/", concurrency + "/_Concurrency.swiftmodule/"} {
						if !bytes.Contains(trace, []byte(module)) {
							t.Fatalf("missing module load from %s", module)
						}
					}
				}
				if staticLink {
					run(t, dir, "llvm-readobj-21", "--coff-directives", "main.obj")
					// Desktop diagnostic only. Inspect the image after dead stripping.
					link := append(paths, "/opt:ref", "/subsystem:console", "/out:static.exe",
						"/libpath:"+root+"/sdk/usr/lib/swift_static/windows/x86_64",
						root+"/sdk/usr/lib/swift/windows/x86_64/swiftrtT.obj", "input.obj", "main.obj", "libswiftCore.lib")
					if name == "StaticAsync" {
						link = append(link, "dispatch.lib", "BlocksRuntime.lib", "mincore.lib", "advapi32.lib", "winmm.lib", "shlwapi.lib")
					}
					if full {
						// Omit the stock Swift library search path so a missing archive fails the link.
						link = append(paths, "/opt:ref", "/subsystem:console", "/out:static.exe",
							root+"/sdk/usr/lib/swift/windows/x86_64/swiftrtT.obj", "input.obj", "main.obj",
							core+"/swiftCore.lib", concurrency+"/swift_Concurrency.lib",
							"/nodefaultlib:libswiftCore.lib", "/nodefaultlib:libswift_Concurrency.lib",
							"/nodefaultlib:libswiftCRT.lib", // The diagnostics call UCRT fflush directly.
							dispatchBuild+"/src/dispatch.lib", dispatchBuild+"/src/BlocksRuntime/BlocksRuntime.lib", "mincore.lib", "ws2_32.lib")
					}
					if port && !full {
						buildSwift(t)
						archive, err := os.ReadFile(root + "/sdk/usr/lib/swift_static/windows/x86_64/libswiftCore.lib")
						if err != nil {
							t.Fatal(err)
						}
						if err := os.WriteFile(dir+"/libswiftCore.lib", archive, 0600); err != nil {
							t.Fatal(err)
						}
						rt := root + "/swift-games/runtime/CMakeFiles/swiftRuntimeCore.dir/"
						replaced := []string{root + "/swift-games/stubs/CMakeFiles/swiftStdlibStubs.dir/LibcShims.cpp.obj",
							rt + "RuntimeErrorReporting.cpp.obj", "Backtrace.cpp.obj", rt + "LibPrespecialized.cpp.obj"}
						// The stock SDK includes Backtrace even when standalone Core omits it.
						swift := root + "/swift-swift-6.4.3-RELEASE"
						run(t, dir, "clang-cl", append(cc, "/I"+root+"/swift-games/include", "/I"+swift+"/include", "/I"+swift+"/stdlib/public/SwiftShims",
							"/I"+swift+"/stdlib/include", "/DSWIFT_INLINE_NAMESPACE=__runtime", "/DSWIFT_STATIC_STDLIB",
							"/DswiftCore_EXPORTS", "/DNDEBUG", "/O2", "/Gy", "/FoBacktrace.cpp.obj", swift+"/stdlib/public/runtime/Backtrace.cpp")...)
						run(t, dir, "llvm-ar-21", append([]string{"rcs", "libswiftCore.lib"}, replaced...)...)
						link = append(link, "/libpath:"+dir)
					}
					if dispatchPort && !full {
						_, dispatchBuild = buildDispatch(t)
						swift := root + "/swift-swift-6.4.3-RELEASE"
						run(t, dir, "clang-cl", append(cc, "/I"+root+"/swift-games/include", "/I"+swift+"/include", "/I"+swift+"/stdlib/public/SwiftShims",
							"/I"+swift+"/stdlib/include", "/DSWIFT_INLINE_NAMESPACE=__runtime", "/DSWIFT_STATIC_STDLIB",
							"/Dswift_Concurrency_EXPORTS", "/DNDEBUG", "/O2", "/Gy", "/FoClock.cpp.obj", swift+"/stdlib/public/Concurrency/Clock.cpp")...)
						archive, err := os.ReadFile(root + "/sdk/usr/lib/swift_static/windows/x86_64/libswift_Concurrency.lib")
						if err != nil {
							t.Fatal(err)
						}
						if err := os.WriteFile(dir+"/libswift_Concurrency.lib", archive, 0600); err != nil {
							t.Fatal(err)
						}
						run(t, dir, "llvm-ar-21", "rcs", "libswift_Concurrency.lib", "Clock.cpp.obj")
						link = append(link, "libswift_Concurrency.lib", dispatchBuild+"/src/dispatch.lib", dispatchBuild+"/src/BlocksRuntime/BlocksRuntime.lib", "mincore.lib", "ws2_32.lib")
					}
					if gpu {
						// The scalar interop boundary must link without the Swift C++ overlays.
						link = append(link, "/wholearchive:graphics/graphics.lib", "d3d12.lib", "dxgi.lib", "user32.lib", "/nodefaultlib:libswiftCxx.lib", "/nodefaultlib:libswiftCxxStdlib.lib")
					}
					if name == "Scheduling" || name == "DispatchPort" {
						link = schedulingLink(t, link)
					}
					run(t, dir, "lld-link", link...)
					auditGamesImports(t, dir+"/static.exe", root+"/runtime")
					if gpu && !t.Failed() {
						if err := os.Rename(dir+"/static.exe", dir+"/d3d12.exe"); err != nil {
							t.Fatal(err)
						}
						runProton(t, dir+"/d3d12.exe", root+"/runtime", 0, "Swift D3D12 readback ok")
					}
					if name == "Scheduling" && !t.Failed() {
						runProton(t, dir+"/static.exe", root+"/runtime", 0, "Cancellation completed")
					}
					if name == "DispatchPort" && !t.Failed() {
						runProton(t, dir+"/static.exe", root+"/runtime", 0, "Async control completed")
					}
					if name == "CoreBehavior" && !t.Failed() {
						runProton(t, dir+"/static.exe", root+"/runtime", 0, "Core behavior ok")
					}
				}
			})
		}
		t.Run("Runtime", func(t *testing.T) {
			for _, fixture := range []string{"WindowsInput", "Foundation", "Callback"} {
				t.Run(fixture, func(t *testing.T) {
					auditGamesImports(t, filepath.Dir(root)+"/windows/native-comparison/"+fixture+"/input.exe", root+"/runtime")
				})
			}
		})
	})
	input := func(t *testing.T, triple, source, marker string) {
		dir := t.TempDir()
		key, err := filepath.Abs("../../../foundation/Sources/NucleusInput/PhysicalKey.swift")
		if err != nil {
			t.Fatal(err)
		}
		args := []string{"-target", triple}
		if triple == target {
			args = append(args, "-sdk", root+"/sdk", "-resource-dir", root+"/sdk/usr/lib/swift",
				"-module-cache-path", dir+"/cache")
			for _, inc := range includes {
				args = append(args, "-Xcc", "-isystem", "-Xcc", root+"/"+inc)
			}
		}
		run(t, dir, "swiftc", append(args, "-parse-as-library", "-module-name", "NucleusInput",
			"-emit-module", "-emit-object", key, "-o", "input.obj")...)
		if source == "Callback.swift" {
			run(t, dir, "clang-cl", append(clang, "/DBUILD_PROBE", "/Focallback.obj", src+"/Callback.cpp")...)
			run(t, dir, "lld-link", append(paths, "/dll", "/out:CallbackProbe.dll", "callback.obj")...)
			args = append(args, "-I", src, "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20")
		}
		if source != "main.swift" {
			args = append(args, "-parse-as-library")
		}
		if triple == target {
			run(t, dir, "swiftc", append(args, "-I", ".", "-emit-object", src+"/"+source, "-o", "main.obj")...)
			lib := root + "/sdk/usr/lib/swift/windows/x86_64"
			paths := append(paths, "/libpath:"+lib, lib+"/swiftrt.obj")
			if source == "Window.swift" {
				run(t, dir, "lld-link", append(paths, "/subsystem:console", "/out:window.exe", "user32.lib", "main.obj")...)
				runProton(t, dir+"/window.exe", root+"/runtime", 0, marker)
				return
			}
			if source == "Callback.swift" {
				run(t, dir, "lld-link", append(paths, "/subsystem:console", "/out:input.exe", "CallbackProbe.lib", "main.obj")...)
				runProton(t, dir+"/input.exe", root+"/runtime", 0, marker, dir+"/CallbackProbe.dll")
				return
			}
			run(t, dir, "lld-link", append(paths, "/dll", "/out:NucleusInput.dll", "input.obj")...)
			run(t, dir, "lld-link", append(paths, "/subsystem:console", "/out:input.exe", "NucleusInput.lib", "main.obj")...)
			files := []string{dir + "/NucleusInput.dll"}
			if source == "AsyncControl.swift" || source == "AsyncInput.swift" {
				files = append(files, desktopDispatch(t))
			}
			runProton(t, dir+"/input.exe", root+"/runtime", 0, marker, files...)
			return
		}
		run(t, dir, "swiftc", append(args, "-I", ".", src+"/"+source, "input.obj", "-o", "input.exe")...)
		if !bytes.Contains(run(t, dir, dir+"/input.exe"), []byte(marker)) {
			t.Fatalf("missing %q", marker)
		}
	}
	t.Run("LinuxInput", func(t *testing.T) { input(t, "x86_64-unknown-linux-gnu", "main.swift", "NucleusInput ok") })
	t.Run("WindowsInput", func(t *testing.T) { input(t, target, "main.swift", "NucleusInput ok") })
	t.Run("LinuxAsync", func(t *testing.T) { input(t, "x86_64-unknown-linux-gnu", "AsyncInput.swift", "Foundation async ok") })
	t.Run("AsyncControl", func(t *testing.T) { input(t, target, "AsyncControl.swift", "Async control completed") })
	t.Run("Foundation", func(t *testing.T) { input(t, target, "AsyncInput.swift", "Foundation async ok") })
	t.Run("Callback", func(t *testing.T) { input(t, target, "Callback.swift", "MSVC callback ok") })
	t.Run("Window", func(t *testing.T) { input(t, target, "Window.swift", "Win32 lifecycle ok") })
	t.Run("Vulkan", func(t *testing.T) {
		if os.Getenv("NUCLEUS_WINDOWS_VULKAN") != "1" {
			t.Skip("opt in to isolated GPU probe")
		}
		dir := t.TempDir()
		run(t, dir, "clang-cl", append(clang, "/I"+root+"/../../swift-vulkan/Sources/VulkanC", "/Fosurface.obj", src+"/Surface.cpp")...)
		run(t, dir, "lld-link", append(paths, "/subsystem:console", "/out:surface.exe", "user32.lib", "surface.obj")...)
		runProton(t, dir+"/surface.exe", root+"/runtime", 0, "Vulkan surface ok")
	})
	t.Run("Control", func(t *testing.T) {
		dir := t.TempDir()
		run(t, dir, "swiftc", "-target", target, "-parse-stdlib", "-parse-as-library",
			"-emit-object", src+"/control.swift", "-o", "swift.obj")
		run(t, dir, "clang-cl", "--target="+target, "/c", "/GS-", "/Focontrol.obj", src+"/control.cpp")
		run(t, dir, "lld-link", "/nodefaultlib", "/entry:entry", "/subsystem:console",
			"/out:control.exe", "control.obj", "swift.obj")
		exe := dir + "/control.exe"
		f, err := pe.Open(exe)
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		header, ok := f.OptionalHeader.(*pe.OptionalHeader64)
		if !ok || f.Machine != pe.IMAGE_FILE_MACHINE_AMD64 || header.DataDirectory[pe.IMAGE_DIRECTORY_ENTRY_IMPORT].Size != 0 {
			t.Fatal("expected AMD64 PE32+ without imports")
		}
		t.Log("AMD64 PE32+ without imports")
		runProton(t, exe, dir, 37, "")
	})
}

func windowsGPUProbe(exe string) bool {
	return filepath.Base(exe) == "surface.exe" || filepath.Base(exe) == "d3d12.exe"
}

// Keep the GPU, DLLs and private prefix identical across display servers.
// Only the session that owns Xwayland can resolve its socket.
func protonCommand(t *testing.T, ctx context.Context, proton, exe, runtime, capture string, args, dlls []string) *exec.Cmd {
	t.Helper()
	cmd := exec.CommandContext(ctx, "bwrap", "--unshare-all", "--die-with-parent", "--new-session",
		"--ro-bind", "/usr", "/usr", "--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib",
		"--symlink", "usr/lib64", "/lib64", "--ro-bind", "/etc/fonts", "/etc/fonts",
		"--ro-bind", "/etc/passwd", "/etc/passwd", "--proc", "/proc", "--dev", "/dev",
		"--ro-bind", "/sys/devices/system/cpu", "/sys/devices/system/cpu",
		"--tmpfs", "/tmp", "--dir", "/tmp/home", "--dir", "/tmp/steam", "--dir", "/tmp/data",
		"--overlay-src", proton, "--tmp-overlay", "/proton",
		"--overlay-src", runtime, "--tmp-overlay", "/tmp/app",
		"--ro-bind", exe, "/tmp/app/probe.exe", "--chdir", "/tmp",
		"--dir", "/tmp/.X11-unix")
	if windowsGPUProbe(exe) {
		node := os.Getenv("NUCLEUS_TEST_DRM_RENDER_NODE")
		device, err := filepath.EvalSymlinks("/sys/class/drm/" + filepath.Base(node) + "/device")
		if err != nil || !regexp.MustCompile(`^/dev/dri/renderD[0-9]+$`).MatchString(node) {
			t.Fatal("expected the designated DRM render node")
		}
		info, err := os.ReadFile("/proc/driver/nvidia/gpus/" + filepath.Base(device) + "/information")
		minor := regexp.MustCompile(`Device Minor:\s+(\d+)`).FindSubmatch(info)
		if err != nil || minor == nil {
			t.Fatal("cannot map render node to NVIDIA device")
		}
		for _, path := range []string{node, fmt.Sprintf("/dev/nvidia%s", minor[1]), "/dev/nvidiactl", "/dev/nvidia-uvm", "/dev/nvidia-modeset"} {
			cmd.Args = append(cmd.Args, "--dev-bind", path, path)
		}
		for _, path := range []string{"/sys/class/drm", device, "/proc/driver/nvidia", "/etc/ld.so.cache"} {
			cmd.Args = append(cmd.Args, "--ro-bind", path, path)
		}
		cmd.Args = append(cmd.Args, "--setenv", "VK_DRIVER_FILES", "/usr/share/vulkan/icd.d/nvidia_icd.json")
	}
	if filepath.Base(exe) == "d3d12.exe" {
		for dll, provider := range map[string]string{"d3d12": "vkd3d-proton", "d3d12core": "vkd3d-proton", "dxgi": "dxvk"} {
			lib := filepath.Join(proton, "files/lib/wine", provider, "x86_64-windows", dll+".dll")
			cmd.Args = append(cmd.Args, "--ro-bind", lib, "/tmp/app/"+dll+".dll")
		}
	}
	for _, dll := range dlls {
		cmd.Args = append(cmd.Args, "--ro-bind", dll, "/tmp/app/"+filepath.Base(dll))
	}
	display := `__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json Xvfb -displayfd 3 -nolisten tcp 3>/tmp/display &
			while ! test -s /tmp/display; do kill -0 "$!"; sleep 0.05; done
			export DISPLAY=:$(cat /tmp/display)`
	if capture != "" {
		display = ""
		cmd.Args = append(cmd.Args, "--ro-bind", "@socket@", "@socket@", "--bind", capture, "/tmp/capture", "--setenv", "NUCLEUS_WINDOWS_CAPTURE", "1")
	}
	if os.Getenv("NUCLEUS_WINDOWS_WATCH") == "stacks" && slices.Contains([]string{"static.exe", "work.exe", "input.exe"}, filepath.Base(exe)) {
		dir := t.TempDir()
		source, err := filepath.Abs("testdata/windows/SchedulingStacks.cpp")
		if err != nil {
			t.Fatal(err)
		}
		_, paths, flags := windowsProbeInputs(windowsRoot(t), "x86_64-unknown-windows-msvc")
		for _, command := range [][]string{
			append(append([]string{"clang-cl"}, flags...), source, "/Fostacks.obj"),
			append([]string{"lld-link", "/out:stacks.exe", "stacks.obj", "dbghelp.lib"}, paths...),
		} {
			build := exec.CommandContext(ctx, command[0], command[1:]...)
			build.Dir = dir
			if out, err := build.CombinedOutput(); err != nil {
				t.Fatalf("build stack observer: %v\n%s", err, out)
			}
		}
		cmd.Args = append(cmd.Args, "--ro-bind", dir+"/stacks.exe", "/tmp/app/stacks.exe", "--setenv", "NUCLEUS_WINDOWS_STACKS", "1")
	}
	cmd.Args = append(cmd.Args, "sh", "-ec", display+`
			/proton/proton getcompatpath /tmp/app/probe.exe
			if test -n "$NUCLEUS_WINDOWS_STACKS"; then
				exec /proton/proton runinprefix /tmp/app/stacks.exe
			fi
			if test -n "$NUCLEUS_WINDOWS_WATCH"; then
				(
					sleep 8
					pid=$(/proton/proton runinprefix winedbg --command 'info proc' 2>&1 |
						sed -n "s/^ *\([0-9a-f]*\) .*'probe\.exe'.*/\1/p")
					test -n "$pid" || exit 0
					printf 'attach 0x%s\nbt all\ndetach\nquit\n' "$pid" |
						/proton/proton runinprefix winedbg
				) &
			fi
			if test -n "$NUCLEUS_WINDOWS_CAPTURE"; then
				/proton/proton runinprefix /tmp/app/probe.exe "$@"
				touch /tmp/capture/success
			else
				exec /proton/proton runinprefix /tmp/app/probe.exe "$@"
			fi`, "probe")
	cmd.Args = append(cmd.Args, args...)
	cmd.Env = []string{"PATH=/usr/bin:/bin", "HOME=/tmp/home", "LANG=C.UTF-8",
		"WINEDEBUG=" + os.Getenv("NUCLEUS_WINEDEBUG"),
		"STEAM_COMPAT_CLIENT_INSTALL_PATH=/tmp/steam", "STEAM_COMPAT_DATA_PATH=/tmp/data"}
	if filepath.Base(exe) == "d3d12.exe" {
		cmd.Env = append(cmd.Env, "VKD3D_DEBUG=info", "WINEDLLOVERRIDES=d3d12,d3d12core,dxgi=n")
		if os.Getenv("NUCLEUS_WINDOWS_WATCH") == "1" {
			cmd.Env = append(cmd.Env, "NUCLEUS_WINDOWS_WATCH=1")
		}
		if mode := os.Getenv("NUCLEUS_WINDOWS_COPY_TIMING"); capture == "" && (mode == "1" || mode == "graphite") {
			cmd.Env = append(cmd.Env, "NUCLEUS_WINDOWS_COPY_TIMING="+mode)
		}
	}
	return cmd
}

// WindowsPanel supplies the external KMS fixture with the same consumer as
// TestWindowsNative/Execute/D3D12. The launch descriptor stays local.
func WindowsPanel(t *testing.T, capture string) (*exec.Cmd, string, string) {
	t.Helper()
	root := windowsRoot(t)
	fixture, err := filepath.Abs("testdata/windows/graphics")
	if err != nil {
		t.Fatal(err)
	}
	build, _ := windowsBuild(t, root, fixture, os.Getenv("NUCLEUS_WINDOWS_COMBINED") == "1")
	exe := build + "/app/d3d12.exe"
	files := []string{root + "/native-dxc-" + windowsSkiaPin + "/resources/fonts/Roboto-Regular.ttf",
		build + "/icudtl.dat", root + "/target-dxc/dxil.dll", root + "/target-dxc/dxcompiler.dll"}
	proton := leaseProton(t, "")
	return protonCommand(t, t.Context(), proton, exe, root+"/runtime", capture, []string{"d3d12"}, files), windowsFileDigest(t, exe), experimentalTree
}

func runProton(t *testing.T, exe, runtime string, expected int, marker string, dlls ...string) {
	runProtonArgs(t, exe, runtime, expected, marker, nil, dlls...)
}

func runProtonArgs(t *testing.T, exe, runtime string, expected int, marker string, args []string, dlls ...string) {
	if dest := os.Getenv("NUCLEUS_WINDOWS_ARTIFACTS"); dest != "" {
		dir := filepath.Join(dest, filepath.Base(t.Name()))
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		for _, file := range append([]string{exe}, dlls...) {
			data, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			name := filepath.Base(file)
			if err := os.WriteFile(filepath.Join(dir, name), data, 0600); err != nil {
				t.Fatal(err)
			}
			t.Logf("%x  %s", sha256.Sum256(data), name)
		}
	}
	t.Run("Proton", func(t *testing.T) {
		proton := leaseProton(t, "")
		ctx, cancel := context.WithTimeout(t.Context(), time.Minute)
		defer cancel()
		cmd := protonCommand(t, ctx, proton, exe, runtime, "", args, dlls)
		cmd.WaitDelay = 3 * time.Second
		out, err := cmd.CombinedOutput()
		if ctx.Err() != nil || cmd.ProcessState == nil || cmd.ProcessState.ExitCode() != expected || !bytes.Contains(out, []byte(marker)) {
			t.Fatalf("expected exit %d and %q, got %v (%v)\n%s", expected, marker, err, ctx.Err(), out)
		}
		if windowsGPUProbe(exe) {
			t.Logf("%s", out)
		}
		t.Logf("exit %d, marker %q", expected, marker)
	})
}
