package compile_test

import (
	"context"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// bench is a checkout with a task's directory in it, and an environment whose
// producers' outputs are archives of the same small tree.
type bench struct {
	*testing.T
	env       *task.Env
	directory string
	held      string
}

func newBench(t *testing.T) *bench {
	t.Helper()
	t.Setenv(cache.Isolated, t.TempDir())
	workspace, tree := t.TempDir(), t.TempDir()
	b := &bench{T: t, directory: filepath.Join(workspace, ".work", "task"), held: filepath.Join(t.TempDir(), "held.tar")}
	b.write(filepath.Join(tree, "module.modulemap"), "")
	if err := archive.Write(tree, b.held); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(b.directory, 0o755); err != nil {
		t.Fatal(err)
	}
	b.env = &task.Env{
		Workspace: workspace,
		Fetch:     func(context.Context, string, string) (string, error) { return b.held, nil },
		Tree: func(_ context.Context, producer string) (string, error) {
			return filepath.Join(workspace, "trees", producer), nil
		},
	}
	return b
}

func (b *bench) write(path, contents string) {
	b.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		b.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(contents), 0o644); err != nil {
		b.Fatal(err)
	}
}

func (b *bench) stage(plan compile.Plan, host compile.Host) *compile.Inputs {
	b.Helper()
	in, err := compile.Stage(b.Context(), b.env, b.directory, plan, host)
	if err != nil {
		b.Fatal(err)
	}
	return in
}

// native spells a path of the bench as this host does.
func native(path string) string { return filepath.FromSlash(path) }

// A compile stages what it imports where the planner leaves it: the shared
// module cache names the module maps there after the compile's task ends.
func TestImportsAreStagedWhereThePlannerLeavesThem(t *testing.T) {
	b := newBench(t)
	in := b.stage(compile.Plan{Task: "t", Imports: []compile.Import{{Module: "Provider", Producer: "provider", Slot: "interface"}}}, compile.Host{})
	staged := filepath.Join(b.directory, plan.StagedImports, "provider")
	if args, err := in.Arguments([]string{"-I", compile.Imported("provider")}); err != nil || args[1] != staged {
		t.Fatalf("named %v (%v), not %s", args, err, staged)
	}
	if _, err := os.Stat(filepath.Join(staged, "module.modulemap")); err != nil {
		t.Fatal(err)
	}
}

func TestArgumentsAreTheHosts(t *testing.T) {
	b := newBench(t)
	b.write(filepath.Join(b.env.Workspace, "trees", "skia", "include", "skia", "SkTypes.h"), "")
	in := b.stage(compile.Plan{
		Task:  "t",
		Trees: []string{"skia"},
		Files: []compile.File{{Path: "entry.swift", Contents: "import Testing\n"}},
		Sources: compile.Source{
			Directory: compile.Checkout + "/ui", Paths: []string{"A.swift", "B/B.swift"}, Files: []string{"entry.swift"},
		},
		Lists: map[string]compile.Expansion{
			"skia":   {Directories: []string{compile.Tree("skia") + "/include/skia", compile.Tree("skia") + "/include/absent"}, Option: "-isystem", Prefix: "-Xcc"},
			"system": {Packages: []string{"wayland", "drm"}, Prefix: "-Xcc"},
		},
	}, compile.Host{
		Places: map[string]string{"xcode": native("/Applications/Xcode"), "version": "27.3"},
		PackageFlags: func(run func(string, ...string) process.Command, name string) ([]string, error) {
			return []string{"-I/usr/include/" + name}, nil
		},
	})
	out, skia := native(".work/task"), filepath.Join(b.env.Workspace, "trees", "skia")
	sources := []string{native("ui/A.swift"), native("ui/B/B.swift"), filepath.Join(out, "entry.swift")}
	for _, test := range []struct{ args, want []string }{
		{[]string{"-g", "-sdk", "@{xcode}/SDKs/MacOSX@{version}.sdk"}, []string{"-g", "-sdk", native("/Applications/Xcode/SDKs/MacOSX") + "27.3.sdk"}},
		{[]string{"-debug-prefix-map", compile.Checkout + "=."}, []string{"-debug-prefix-map", b.env.Workspace + "=."}},
		{[]string{"-external-plugin-path", "@{xcode}/a#@{xcode}/b"}, []string{"-external-plugin-path", native("/Applications/Xcode/a") + "#" + native("/Applications/Xcode/b")}},
		{[]string{"-o", compile.Out + "/objects/A.o"}, []string{"-o", filepath.Join(out, "objects", "A.o")}},
		{[]string{compile.Sources}, sources},
		{[]string{compile.Primary(1, 3)}, []string{sources[0], "-primary-file", sources[1], "-primary-file", sources[2]}},
		{[]string{compile.List("skia")}, []string{"-Xcc", "-isystem", "-Xcc", filepath.Join(skia, "include", "skia")}},
		{[]string{compile.List("system")}, []string{"-Xcc", "-I/usr/include/wayland", "-Xcc", "-I/usr/include/drm"}},
	} {
		if got, err := in.Arguments(test.args); err != nil || !slices.Equal(got, test.want) {
			t.Errorf("%q is %q (%v), want %q", test.args, got, err, test.want)
		}
	}
	for _, args := range []string{"@{windows-sdk}/Include", compile.List("unknown"), compile.Primary(1, 4), compile.Primary(2, 2)} {
		if got, err := in.Arguments([]string{args}); err == nil {
			t.Errorf("%s is %q, which the plan does not have", args, got)
		}
	}
	// No path of clang's in the checkout says where the checkout is.
	got, err := in.ClangArguments([]string{"-I", compile.Checkout + "/ui/include", "-I" + compile.Tree("skia"), "-DNAME=1"})
	want := []string{"-I", native("./ui/include"), "-I" + native("./trees/skia"), "-DNAME=1"}
	if err != nil || !slices.Equal(got, want) {
		t.Errorf("clang reads %q (%v), want %q", got, err, want)
	}
}

// A third-party package's sources are the ones its tree has, in the order a
// walk meets them.
func TestPackageSourcesAreFoundInTheirTree(t *testing.T) {
	b := newBench(t)
	tree := filepath.Join(b.env.Workspace, "trees", "package")
	for _, name := range []string{"Sources/b.swift", "Sources/a/z.swift", "Sources/a.swift", "Sources/notes.md", "Sources/skip/c.swift", "Sources/skipped.swift", "Tests/t.swift"} {
		b.write(filepath.Join(tree, filepath.FromSlash(name)), "")
	}
	in := b.stage(compile.Plan{Task: "t", Trees: []string{"package"}, Sources: compile.Source{
		Directory: compile.Tree("package") + "/Sources", Extensions: []string{".swift"}, Exclude: []string{"skip", "skipped.swift"},
	}}, compile.Host{})
	want := []string{native("trees/package/Sources/a/z.swift"), native("trees/package/Sources/a.swift"), native("trees/package/Sources/b.swift")}
	if got, err := in.Arguments([]string{compile.Sources}); err != nil || !slices.Equal(got, want) {
		t.Errorf("found %q (%v), want %q", got, err, want)
	}
}

// A client starts on what a compile hands on, so that is complete, and the
// compile's own outputs, once its module has been written.
func TestEarlyOutputsAreHandedOnWithTheModule(t *testing.T) {
	for _, emits := range []string{"", "module"} {
		b := newBench(t)
		b.write(filepath.Join(b.env.Workspace, "ui", "A.swift"), "")
		b.write(filepath.Join(b.env.Workspace, "ui", "B.swift"), "")
		var names []string
		b.env.Execute = func(ctx context.Context, actions []task.Action) error {
			for _, action := range actions {
				names = append(names, action.Name)
				switch strings.TrimPrefix(action.Name, "t.") {
				case "module":
					b.write(filepath.Join(b.directory, "interface", "UI.swiftinterface"), "public func f()\n")
					b.write(filepath.Join(b.directory, "module", "UI.swiftmodule"), "module")
					b.write(filepath.Join(b.directory, "module", "UI.abi.json"), "{}")
				case "compile":
					b.write(filepath.Join(b.directory, "objects", "UI.o"), "object")
				case "imports":
					b.write(filepath.Join(b.directory, compile.ImportsFile), "Swift\nBase\nBase\n")
				}
				if action.Func != nil {
					if err := action.Func(ctx, io.Discard); err != nil {
						return err
					}
				}
			}
			return nil
		}
		var offered map[string]string
		b.env.Offer = func(outputs map[string]string) error {
			offered = outputs
			return nil
		}
		outputs, err := compile.Run(t.Context(), b.env, b.directory, compile.Plan{
			Task: "t", Imports: []compile.Import{{Module: "Base", Producer: "base", Slot: "module"}, {Module: "Unused", Producer: "unused", Slot: "module"}},
			Directories: []string{"interface", "module", "objects"}, Emits: emits, Evidence: true, Contract: true,
			Sources:   compile.Source{Directory: compile.Checkout + "/ui", Paths: []string{"A.swift", "B.swift"}},
			Discarded: []string{"module/UI.abi.json", "module/UI.o"},
			Commands: []compile.Command{
				{Name: "module", Path: "/swift-frontend", Args: []string{"-module-cache-path", compile.Modules, compile.Sources}},
				{Name: "compile", Path: "/swift-frontend", Args: []string{compile.Sources}},
				{Name: compile.Scan, After: []string{"compile"}, Path: "/swift-frontend", Args: []string{compile.Sources}},
			},
			Archives: []compile.Archive{
				{Slot: "interface", Directory: compile.Task + "/interface", Early: true},
				{Slot: "module", Directory: compile.Task + "/module", Early: true},
				{Slot: "objects", Directory: compile.Task + "/objects"},
			},
		}, compile.Host{
			Compiler:    func(context.Context) ([]byte, error) { return []byte("swift"), nil },
			ShowModules: func(directory string) string { return directory },
		})
		if err != nil {
			t.Fatal(err)
		}
		if got := slices.Sorted(maps.Keys(outputs)); !slices.Equal(got, []string{"contract", "imports", "interface", "module", "objects"}) {
			t.Errorf("wrote %v", got)
		}
		if data, err := os.ReadFile(outputs["imports"]); err != nil || string(data) != "Base\n" {
			t.Errorf("reported the imports %q (%v)", data, err)
		}
		if data, err := os.ReadFile(outputs["contract"]); err != nil || !strings.HasPrefix(string(data), `"UI.swiftinterface"`) {
			t.Errorf("wrote the contract %q (%v)", data, err)
		}
		modules := filepath.Join(t.TempDir(), "module")
		if err := archive.Extract(outputs["module"], modules); err != nil {
			t.Fatal(err)
		}
		if _, err := os.Stat(filepath.Join(modules, "UI.abi.json")); err == nil {
			t.Error("the module holds a file the plan discards")
		}
		if emits == "" {
			if offered != nil || slices.Contains(names, "t.offer") {
				t.Errorf("handed on %v though no command ends early", offered)
			}
			continue
		}
		for _, slot := range []string{"interface", "module", "contract"} {
			if offered[slot] == "" || offered[slot] != outputs[slot] {
				t.Errorf("handed on %q as the %s and returned %q", offered[slot], slot, outputs[slot])
			}
		}
		if len(offered) != 3 {
			t.Errorf("handed on %v", offered)
		}
	}
}

// Clang compiles each source into an object of its own, and what its depfiles
// name of the imports is what the sources include.
func TestClangReportsTheHeadersItReads(t *testing.T) {
	// A native separator, a Make-escaped separator, and a forward slash
	// are all valid in Clang's output. Include a path with a space and
	// an unrelated header whose name resembles another module.
	for _, separator := range []string{`\`, `\\`, "/"} {
		b := newBench(t)
		b.write(filepath.Join(b.env.Workspace, "loader", "a.c"), "")
		b.write(filepath.Join(b.env.Workspace, "loader", "b", "b.cpp"), "")
		b.write(filepath.Join(b.env.Workspace, "loader", "include", "Loader.h"), "")
		header := func(producer string) string {
			return strings.Join([]string{"C:", "bitmeadow build", plan.StagedImports, producer, "include", "bridge.h"}, separator)
		}
		var ran [][]string
		b.env.Execute = func(_ context.Context, actions []task.Action) error {
			for _, action := range actions {
				ran = append(ran, append([]string{action.Name}, action.Command.Args...))
				args := action.Command.Args
				reads := header("vulkan") + " \\\n " + header("unusedExtra")
				if slices.Contains(args, "-std=c++20") {
					reads = header("trace")
				}
				b.write(args[slices.Index(args, "-MF")+1], "Loader.o: "+reads)
				b.write(args[slices.Index(args, "-o")+1], "object")
			}
			return nil
		}
		outputs, err := compile.Run(t.Context(), b.env, b.directory, compile.Plan{
			Task: "t", Evidence: true, Directories: []string{"objects"},
			Imports: []compile.Import{
				{Module: "VulkanC", Producer: "vulkan", Slot: "interface"}, {Module: "Trace", Producer: "trace", Slot: "interface"},
				{Module: "Unused", Producer: "unused", Slot: "interface"},
			},
			Headers: &compile.Headers{Module: "Loader", Directory: compile.Checkout + "/loader/include", To: "interface"},
			Sources: compile.Source{Directory: compile.Checkout + "/loader", Paths: []string{"a.c", "b/b.cpp"}},
			Clang:   &compile.Clang{Path: "/clang", Args: []string{"-g"}, Cxx: []string{"-x", "c++", "-std=c++20"}, NamesObject: true},
			Archives: []compile.Archive{
				{Slot: "interface", Directory: compile.Task + "/interface"}, {Slot: "objects", Directory: compile.Task + "/objects"},
			},
		}, compile.Host{})
		if err != nil {
			t.Fatal(err)
		}
		if len(ran) != 2 || ran[0][0] != "t.a.c" || ran[1][0] != "t.b/b.cpp" || !slices.Contains(ran[1], "-object-file-name=001-b.cpp.o") {
			t.Errorf("ran %q", ran)
		}
		if data, err := os.ReadFile(outputs["imports"]); err != nil || string(data) != "Trace\nVulkanC\n" {
			t.Errorf("with %q the headers are of %q (%v), want Trace and VulkanC", separator, data, err)
		}
		headers := filepath.Join(t.TempDir(), "interface")
		if err := archive.Extract(outputs["interface"], headers); err != nil {
			t.Fatal(err)
		}
		if data, err := os.ReadFile(filepath.Join(headers, "module.modulemap")); err != nil || !strings.Contains(string(data), `umbrella header "Loader.h"`) {
			t.Errorf("the module map is %q (%v)", data, err)
		}
	}
}
