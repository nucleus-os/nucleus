package skia

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"testing"
)

// Test argument boundaries independently of the compiler. In particular,
// a Windows /Fd directory ends in a backslash and must not consume the
// following -c flag. The bracket delimiter must also survive in an arg.
func TestDawnCompilerLauncherPreservesArguments(t *testing.T) {
	cmake, err := exec.LookPath("cmake")
	if err != nil {
		t.Skip("requires CMake")
	}
	dir := t.TempDir()
	launcher := filepath.Join(dir, "compiler.cmake")
	capture := filepath.Join(dir, "capture.cmake")
	if err := os.WriteFile(launcher, []byte(compilerLauncher), 0644); err != nil {
		t.Fatal(err)
	}
	const captureScript = `math(EXPR last "${CMAKE_ARGC}-1")
foreach(i RANGE 4 ${last})
  message("arg ${i}:<${CMAKE_ARGV${i}}>")
endforeach()
`
	if err := os.WriteFile(capture, []byte(captureScript), 0644); err != nil {
		t.Fatal(err)
	}
	args := []string{`/Fdobjects\`, "-c", "--", "two words", "a;b", "a]=]b", "", `a\b`}
	cmd := exec.CommandContext(t.Context(), cmake, append([]string{"-P", launcher, "--", cmake, "-P", capture, "--"}, args...)...)
	cmd.Dir = dir
	got, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("launcher: %v\n%s", err, got)
	}
	var want strings.Builder
	for i, arg := range args {
		fmt.Fprintf(&want, "arg %d:<%s>\n", i+4, arg)
	}
	if text := strings.ReplaceAll(string(got), "\r\n", "\n"); text != want.String() {
		t.Fatalf("arguments changed:\n%s\nwant:\n%s", text, want.String())
	}
}

// Clang's Microsoft ABI mangles the spelling of the main source path
// into anonymous namespaces. Reproduce the actual object from different
// checkout directories, including spaces, through Dawn's CMake launcher.
func TestDawnCompilerLauncherProducesStableCOFF(t *testing.T) {
	cmake, err := exec.LookPath("cmake")
	if err != nil {
		t.Skip("requires CMake")
	}
	clang, err := exec.LookPath("clang-cl")
	if err != nil {
		t.Skip("requires clang-cl")
	}
	var previous []byte
	for _, checkout := range []string{"first checkout", "second checkout"} {
		root := filepath.Join(t.TempDir(), checkout)
		source, build := filepath.Join(root, "source"), filepath.Join(root, "out")
		for _, dir := range []string{source, build} {
			if err := os.MkdirAll(dir, 0755); err != nil {
				t.Fatal(err)
			}
		}
		code := filepath.Join(source, "anonymous.cc")
		if err := os.WriteFile(code, []byte(dawnLauncherProbe), 0644); err != nil {
			t.Fatal(err)
		}
		launcher := filepath.Join(root, "compiler.cmake")
		if err := os.WriteFile(launcher, []byte(compilerLauncher), 0644); err != nil {
			t.Fatal(err)
		}
		cmd := exec.CommandContext(t.Context(), cmake, "-P", launcher, "--", clang,
			"/Brepro", "/Od", "/Foanonymous.obj", "/clang:-ffile-prefix-map="+filepath.ToSlash(source)+"=.", `/Fdobjects\`, "-c", "--", code)
		cmd.Dir = build
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%s: %v\n%s", checkout, err, output)
		}
		object, err := os.ReadFile(filepath.Join(build, "anonymous.obj"))
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Contains(object, []byte("?A0x")) {
			t.Fatal("the compiler did not emit an anonymous namespace symbol")
		}
		if previous != nil && !bytes.Equal(previous, object) {
			t.Fatal("the compiler launcher did not reproduce the object")
		}
		previous = object
	}
}

// Exercise CMake and Ninja themselves with the response-file path the
// Windows build can take for long compiler arguments.
func TestDawnCompilerLauncherWithNinja(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("cross-target CMake probe runs on Linux")
	}
	cmake, err := exec.LookPath("cmake")
	if err != nil {
		t.Skip("requires CMake")
	}
	clang, err := exec.LookPath("clang-cl")
	if err != nil {
		t.Skip("requires clang-cl")
	}
	if _, err := exec.LookPath("ninja"); err != nil {
		t.Skip("requires Ninja")
	}
	var previous []byte
	for _, checkout := range []string{"first checkout", "second checkout"} {
		root := filepath.Join(t.TempDir(), checkout)
		source, build := filepath.Join(root, "source"), filepath.Join(root, "out")
		if err := os.MkdirAll(source, 0755); err != nil {
			t.Fatal(err)
		}
		for name, content := range map[string]string{
			"anonymous.cc":   "namespace { __declspec(noinline) int local(int x) { return x + 7; } } int call(int x) { return local(x); }\n",
			"CMakeLists.txt": "cmake_minimum_required(VERSION 3.20)\nproject(Probe LANGUAGES CXX)\nadd_library(probe OBJECT anonymous.cc)\n",
		} {
			if err := os.WriteFile(filepath.Join(source, name), []byte(content), 0644); err != nil {
				t.Fatal(err)
			}
		}
		launcher := filepath.Join(root, "compiler.cmake")
		if err := os.WriteFile(launcher, []byte(compilerLauncher), 0644); err != nil {
			t.Fatal(err)
		}
		configure := []string{"-S", source, "-B", build, "-G", "Ninja",
			"-DCMAKE_SYSTEM_NAME=Windows", "-DCMAKE_BUILD_TYPE=Release", "-DCMAKE_CXX_COMPILER=" + clang,
			"-DCMAKE_CXX_COMPILER_WORKS=TRUE", "-DCMAKE_CXX_COMPILER_FORCED=TRUE",
			"-DCMAKE_CXX_COMPILER_LAUNCHER=" + cmake + ";-P;" + launcher + ";--",
			`-DCMAKE_CXX_FLAGS=/Brepro /Od "/clang:-ffile-prefix-map=` + filepath.ToSlash(source) + `=." "/clang:-ffile-prefix-map=` + filepath.ToSlash(build) + `=out"`}
		for _, args := range [][]string{configure, {"--build", build, "--verbose"}} {
			cmd := exec.CommandContext(t.Context(), cmake, args...)
			cmd.Env = append(os.Environ(), "CMAKE_NINJA_FORCE_RESPONSE_FILE=1")
			output, err := cmd.CombinedOutput()
			t.Logf("%s: %s", checkout, output)
			if err != nil {
				t.Fatalf("%s: %v\n%s", checkout, err, output)
			}
		}
		object, err := os.ReadFile(filepath.Join(build, "CMakeFiles", "probe.dir", "anonymous.cc.obj"))
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Contains(object, []byte("?A0x")) {
			t.Fatal("the compiler did not emit an anonymous namespace symbol")
		}
		if previous != nil && !bytes.Equal(previous, object) {
			for i := range min(len(previous), len(object)) {
				if previous[i] != object[i] {
					t.Logf("first difference %d: %q versus %q", i, previous[max(0, i-32):min(len(previous), i+80)], object[max(0, i-32):min(len(object), i+80)])
					break
				}
			}
			hash := regexp.MustCompile(`\?A0x[0-9A-F]+`)
			t.Fatalf("Ninja response-file compile did not reproduce the object: %q versus %q", hash.FindAll(previous, -1), hash.FindAll(object, -1))
		}
		previous = object
	}
}
