package macroot

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

// declared is the Xcode the checkout's role declares.
func declared(t testing.TB) string {
	t.Helper()
	baseline, err := role.Load("../../..")
	if err != nil {
		t.Fatal(err)
	}
	return baseline.MacOS.Xcode
}

// compile runs the role's Xcode's clang on a source inside an action that
// owns directory, with flags, and returns what it wrote.
func compile(t *testing.T, xcode Xcode, directory, source string, flags ...string) (string, error) {
	t.Helper()
	root, variables, err := xcode.Action(directory)
	if err != nil {
		t.Fatal(err)
	}
	clang, err := xcode.Tool("clang")
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(directory, "source.c")
	if err := os.WriteFile(path, []byte(source), 0644); err != nil {
		t.Fatal(err)
	}
	arguments := append([]string{"-isysroot", xcode.SDK, "-c", path, "-o", filepath.Join(directory, "source.o")}, flags...)
	output, err := process.Command{Path: clang, Args: arguments, Dir: directory, Env: variables, Isolated: true, Root: root}.Exec().CombinedOutput()
	return string(output), err
}

func TestAnActionCompilesWithXcodeByPathAndNothingOfTheHost(t *testing.T) {
	xcode, err := Role(declared(t))
	if err != nil {
		t.Fatal(err)
	}
	directory, host := t.TempDir(), t.TempDir()
	if output, err := compile(t, xcode, directory, "#include <stdio.h>\nint main(void) { return puts(\"\"); }\n"); err != nil {
		t.Fatalf("a source that includes the SDK did not compile: %v\n%s", err, output)
	}
	if err := os.WriteFile(filepath.Join(host, "host-only.h"), []byte("#define HOST 1\n"), 0644); err != nil {
		t.Fatal(err)
	}
	output, err := compile(t, xcode, directory, "#include <host-only.h>\nint value = HOST;\n", "-I", host)
	if err == nil {
		t.Fatal("a header only the host holds was compiled")
	}
	if !strings.Contains(output, "host-only.h") {
		t.Fatalf("the failure does not name the header:\n%s", output)
	}
}

func TestALinkFailsOnALibraryOnlyTheHostHolds(t *testing.T) {
	xcode, err := Role(declared(t))
	if err != nil {
		t.Fatal(err)
	}
	directory, host := t.TempDir(), t.TempDir()
	root, variables, err := xcode.Action(directory)
	if err != nil {
		t.Fatal(err)
	}
	clang, err := xcode.Tool("clang")
	if err != nil {
		t.Fatal(err)
	}
	run := func(args ...string) (string, error) {
		command := process.Command{Path: clang, Args: append([]string{"-isysroot", xcode.SDK}, args...), Dir: directory, Env: variables, Isolated: true, Root: root}
		output, err := command.Exec().CombinedOutput()
		return string(output), err
	}
	for name, text := range map[string]string{"held.c": "int held(void) { return 0; }\n", "main.c": "int held(void);\nint main(void) { return held(); }\n"} {
		if err := os.WriteFile(filepath.Join(directory, name), []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
	if output, err := run("-dynamiclib", "held.c", "-o", "libheld.dylib"); err != nil {
		t.Fatalf("the library did not build: %v\n%s", err, output)
	}
	if output, err := run("main.c", "-L", directory, "-lheld", "-o", "main"); err != nil {
		t.Fatalf("a program did not link the action's own library: %v\n%s", err, output)
	}
	if err := os.Rename(filepath.Join(directory, "libheld.dylib"), filepath.Join(host, "libheld.dylib")); err != nil {
		t.Fatal(err)
	}
	output, err := run("main.c", "-L", host, "-lheld", "-o", "main")
	if err == nil {
		t.Fatal("a library only the host holds was linked")
	}
	if !strings.Contains(output, "held") {
		t.Fatalf("the failure does not name the library:\n%s", output)
	}
}

func TestAnActionFindsXcodesProgramByNameAlone(t *testing.T) {
	xcode, err := Role(declared(t))
	if err != nil {
		t.Fatal(err)
	}
	directory, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	// The system's launcher of the name asks the host for its Xcode and is
	// refused. Xcode's own Git reads its configuration and starts its
	// helpers beside itself, wherever the host keeps Xcode.
	root, variables, err := xcode.Action(directory)
	if err != nil {
		t.Fatal(err)
	}
	command := process.Command{Path: "/bin/sh", Args: []string{"-c", "command -v git && git --exec-path && git init -q repository && git -C repository config --list"}, Dir: directory, Env: variables, Isolated: true, Root: root}
	output, err := command.Exec().CombinedOutput()
	if err != nil {
		t.Fatalf("git did not run by name: %v\n%s", err, output)
	}
	lines := strings.Split(string(output), "\n")
	if lines[0] != filepath.Join(xcode.Developer, "usr", "bin", "git") || lines[1] != filepath.Join(xcode.Developer, "usr", "libexec", "git-core") {
		t.Fatalf("the name found %q, whose helpers are in %q", lines[0], lines[1])
	}
}

// BenchmarkStart times one program's start on the host and inside an
// action: what confinement adds to each program a recipe starts.
func BenchmarkStart(b *testing.B) {
	xcode, err := Role(declared(b))
	if err != nil {
		b.Fatal(err)
	}
	directory := b.TempDir()
	root, variables, err := xcode.Action(directory)
	if err != nil {
		b.Fatal(err)
	}
	b.Run("host", func(b *testing.B) {
		for b.Loop() {
			if err := (process.Command{Path: "/usr/bin/true", Dir: directory, Env: variables}).Exec().Run(); err != nil {
				b.Fatal(err)
			}
		}
	})
	b.Run("action", func(b *testing.B) {
		for b.Loop() {
			command := process.Command{Path: "/usr/bin/true", Dir: directory, Env: variables, Isolated: true, Root: root, Report: "collider-benchmark"}
			if err := command.Exec().Run(); err != nil {
				b.Fatal(err)
			}
		}
	})
}

func TestAProgramAnActionStartsKeepsItsLibraryPaths(t *testing.T) {
	xcode, err := Role(declared(t))
	if err != nil {
		t.Fatal(err)
	}
	directory := t.TempDir()
	root, variables, err := xcode.Action(directory)
	if err != nil {
		t.Fatal(err)
	}
	clang, err := xcode.Tool("clang")
	if err != nil {
		t.Fatal(err)
	}
	source, program := filepath.Join(directory, "paths.c"), filepath.Join(directory, "paths")
	text := "#include <stdio.h>\n#include <stdlib.h>\nint main(void) { const char *paths = getenv(\"DYLD_FRAMEWORK_PATH\"); return puts(paths ? paths : \"none\") < 0; }\n"
	if err := os.WriteFile(source, []byte(text), 0644); err != nil {
		t.Fatal(err)
	}
	build := process.Command{Path: clang, Args: []string{"-isysroot", xcode.SDK, source, "-o", program}, Dir: directory, Env: variables, Isolated: true, Root: root}
	if output, err := build.Exec().CombinedOutput(); err != nil {
		t.Fatalf("the program did not build: %v\n%s", err, output)
	}
	// The system starts the profile's own program without these variables.
	run := process.Command{Path: program, Dir: directory, Env: append(variables, "DYLD_FRAMEWORK_PATH=/frameworks"), Isolated: true, Root: root}
	output, err := run.Exec().CombinedOutput()
	if err != nil || strings.TrimSpace(string(output)) != "/frameworks" {
		t.Fatalf("the program saw %q: %v", output, err)
	}
}

func TestAnActionsEnvironmentNamesItsOwnDirectoriesAndNothingOfTheCallers(t *testing.T) {
	xcode, err := Role(declared(t))
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("SDKROOT", "/caller/sdk")
	t.Setenv("CPATH", "/caller/include")
	directory, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	root, variables, err := xcode.Action(directory)
	if err != nil {
		t.Fatal(err)
	}
	output, err := process.Command{Path: "/usr/bin/env", Dir: directory, Env: variables, Isolated: true, Root: root}.Exec().Output()
	if err != nil {
		t.Fatal(err)
	}
	seen := map[string]string{}
	for line := range strings.Lines(string(output)) {
		name, value, _ := strings.Cut(strings.TrimSpace(line), "=")
		seen[name] = value
	}
	expected := map[string]string{
		"HOME": filepath.Join(directory, "home"), "CFFIXED_USER_HOME": filepath.Join(directory, "home"),
		"TMPDIR": filepath.Join(directory, "tmp"), "TZ": "UTC",
		"PATH":          filepath.Join(xcode.Toolchain(), "bin") + ":" + filepath.Join(xcode.Developer, "usr", "bin") + ":" + Path,
		"DEVELOPER_DIR": xcode.Developer, "SDKROOT": xcode.SDK, "GIT_CEILING_DIRECTORIES": directory,
	}
	for name, value := range expected {
		if seen[name] != value {
			t.Errorf("%s is %q, expected %q", name, seen[name], value)
		}
		delete(seen, name)
	}
	if len(seen) > 0 {
		t.Errorf("the action also sees %v", seen)
	}
	// The action writes where its environment sends a program's files.
	for _, name := range []string{"home", "tmp"} {
		target := filepath.Join(directory, name, "written")
		command := process.Command{Path: "/usr/bin/touch", Args: []string{target}, Env: variables, Isolated: true, Root: root}
		if output, err := command.Exec().CombinedOutput(); err != nil {
			t.Errorf("the action did not write %s: %v: %s", target, err, output)
		}
	}
}
