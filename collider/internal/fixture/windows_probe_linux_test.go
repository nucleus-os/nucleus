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
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/winproton"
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

func windowsFileDigest(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return fmt.Sprintf("%x", sha256.Sum256(data))
}

// Opt in explicitly. These experiments probe local tools outside the product graph.
func TestWindowsProbe(t *testing.T) {
	if os.Getenv("BITMEADOW_WINDOWS_PROBE") != "1" {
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
		ctx, cancel := context.WithTimeout(t.Context(), time.Minute)
		defer cancel()
		cmd := exec.CommandContext(ctx, tool, args...)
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
	// Dispatch with the main queue fix, and the DLLs a program loads in place
	// of the SDK's, whose exports they match.
	desktopDispatch := func(t *testing.T) (string, []string) {
		tree := windowsDispatch(t)
		exports := func(file string) []string {
			out, err := exec.CommandContext(t.Context(), "llvm-readobj-21", "--coff-exports", file).CombinedOutput()
			if err != nil {
				t.Fatalf("inspect Dispatch exports: %v\n%s", err, out)
			}
			return regexp.MustCompile(`Ordinal: [0-9]+\s+Name: \S+`).FindAllString(string(out), -1)
		}
		var dlls []string
		for _, name := range []string{"dispatch.dll", "BlocksRuntime.dll"} {
			dll := tree + "/bin/" + name
			want, got := exports(root+"/runtime/"+name), exports(dll)
			if len(want) == 0 || !slices.Equal(want, got) {
				t.Fatalf("%s export names or ordinals differ from SDK (%d vs %d)", name, len(got), len(want))
			}
			t.Logf("Desktop %s %s matches %d SDK exports", name, windowsFileDigest(t, dll), len(got))
			dlls = append(dlls, dll)
		}
		return tree, dlls
	}
	input := func(t *testing.T, triple, source, marker string) {
		dir := t.TempDir()
		key, err := filepath.Abs("../../../frameworks/foundation/Sources/BitmeadowInput/PhysicalKey.swift")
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
		run(t, dir, "swiftc", append(args, "-parse-as-library", "-module-name", "BitmeadowInput",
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
			run(t, dir, "lld-link", append(paths, "/dll", "/out:BitmeadowInput.dll", "input.obj")...)
			run(t, dir, "lld-link", append(paths, "/subsystem:console", "/out:input.exe", "BitmeadowInput.lib", "main.obj")...)
			files := []string{dir + "/BitmeadowInput.dll"}
			if source == "AsyncControl.swift" || source == "AsyncInput.swift" {
				_, dlls := desktopDispatch(t)
				files = append(files, dlls...)
			}
			runProton(t, dir+"/input.exe", root+"/runtime", 0, marker, files...)
			return
		}
		run(t, dir, "swiftc", append(args, "-I", ".", src+"/"+source, "input.obj", "-o", "input.exe")...)
		if !bytes.Contains(run(t, dir, dir+"/input.exe"), []byte(marker)) {
			t.Fatalf("missing %q", marker)
		}
	}
	t.Run("LinuxInput", func(t *testing.T) { input(t, "x86_64-unknown-linux-gnu", "main.swift", "BitmeadowInput ok") })
	t.Run("WindowsInput", func(t *testing.T) { input(t, target, "main.swift", "BitmeadowInput ok") })
	t.Run("LinuxAsync", func(t *testing.T) { input(t, "x86_64-unknown-linux-gnu", "AsyncInput.swift", "Foundation async ok") })
	t.Run("AsyncControl", func(t *testing.T) { input(t, target, "AsyncControl.swift", "Async control completed") })
	t.Run("Foundation", func(t *testing.T) { input(t, target, "AsyncInput.swift", "Foundation async ok") })
	t.Run("Callback", func(t *testing.T) { input(t, target, "Callback.swift", "MSVC callback ok") })
	t.Run("Window", func(t *testing.T) { input(t, target, "Window.swift", "Win32 lifecycle ok") })
	// The main queue stays on the thread that entered dispatch_main, without Swift.
	t.Run("DispatchMain", func(t *testing.T) {
		dir := t.TempDir()
		tree, dlls := desktopDispatch(t)
		run(t, dir, "clang-cl", append(clang, "/I"+tree+"/include", "/Fowork.obj", src+"/DispatchMain.cpp")...)
		run(t, dir, "lld-link", append(paths, "/subsystem:console", "/out:work.exe", "work.obj", tree+"/lib/dispatch.lib")...)
		runProton(t, dir+"/work.exe", root+"/runtime", 0, "Main queue resumed", dlls...)
	})
	t.Run("Vulkan", func(t *testing.T) {
		if os.Getenv("BITMEADOW_WINDOWS_VULKAN") != "1" {
			t.Skip("opt in to isolated GPU probe")
		}
		dir := t.TempDir()
		headers, err := filepath.Abs("../../../bindings/vulkan/Sources/VulkanC")
		if err != nil {
			t.Fatal(err)
		}
		run(t, dir, "clang-cl", append(clang, "/I"+headers, "/Fosurface.obj", src+"/Surface.cpp")...)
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
	return filepath.Base(exe) == "surface.exe"
}

func protonCommand(t *testing.T, ctx context.Context, proton, exe, runtime string, dlls []string) *exec.Cmd {
	t.Helper()
	cmd := exec.CommandContext(ctx, "bwrap", winproton.Sandbox(proton, runtime)...)
	cmd.Args = append(cmd.Args, "--ro-bind", exe, winproton.AppMount+"/probe.exe")
	if windowsGPUProbe(exe) {
		gpu, err := winproton.GPU(winproton.RenderNode(os.Getenv("BITMEADOW_TEST_DRM_RENDER_NODE")))
		if err != nil {
			t.Fatal(err)
		}
		cmd.Args = append(cmd.Args, gpu...)
	}
	for _, dll := range dlls {
		cmd.Args = append(cmd.Args, "--ro-bind", dll, "/tmp/app/"+filepath.Base(dll))
	}
	if os.Getenv("BITMEADOW_WINDOWS_WATCH") == "stacks" && slices.Contains([]string{"work.exe", "input.exe"}, filepath.Base(exe)) {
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
		cmd.Args = append(cmd.Args, "--ro-bind", dir+"/stacks.exe", "/tmp/app/stacks.exe", "--setenv", "BITMEADOW_WINDOWS_STACKS", "1")
	}
	cmd.Args = append(cmd.Args, "sh", "-ec", winproton.HeadlessDisplay+`
			/proton/proton getcompatpath /tmp/app/probe.exe
			if test -n "$BITMEADOW_WINDOWS_STACKS"; then
				exec /proton/proton runinprefix /tmp/app/stacks.exe
			fi
			exec /proton/proton runinprefix /tmp/app/probe.exe`, "probe")
	cmd.Env = winproton.Environment(os.Getenv("BITMEADOW_WINEDEBUG"))
	return cmd
}

func runProton(t *testing.T, exe, runtime string, expected int, marker string, dlls ...string) {
	if dest := os.Getenv("BITMEADOW_WINDOWS_ARTIFACTS"); dest != "" {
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
		cmd := protonCommand(t, ctx, proton, exe, runtime, dlls)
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
