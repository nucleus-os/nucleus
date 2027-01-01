package framework_test

import (
	"context"
	"encoding/json"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/environment"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	. "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/testlane"
)

// The invalidation matrix: each row changes one thing about a checkout and
// states which keys it reaches and which it leaves. The checkout is a
// fixture holding Collider's own recipes beside a small product, so the
// keys are the ones the recipes derive, without a compiler.

// fixture is a checkout: Collider's recipe sources, the toolchain
// declarations, and the product's sources.
type fixture struct {
	t        *testing.T
	root     string
	declared Declarations
	release  Configuration
	restore  bool
}

func newFixture(t *testing.T) *fixture {
	t.Helper()
	// A checkout is where Git says it is. macOS reaches its temporary
	// directories through a link, which a compiler would resolve and no
	// prefix map would then match.
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	f := &fixture{t: t, root: root, release: Release}
	// Collider's own sources are the recipes' identity.
	collider, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	err = filepath.WalkDir(collider, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		name := entry.Name()
		if entry.IsDir() {
			if strings.HasPrefix(name, ".") && path != collider {
				return filepath.SkipDir
			}
			return nil
		}
		recipe := filepath.Ext(name) == ".go" && !strings.HasSuffix(name, "_test.go")
		if !recipe && name != "go.mod" && name != "go.sum" && name != "roles.json" {
			return nil
		}
		relative, err := filepath.Rel(collider, path)
		if err != nil {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		f.write(filepath.Join("collider", relative), string(data))
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	inputs, err := os.ReadFile(filepath.Join(collider, "..", role.ToolchainInputs))
	if err != nil {
		t.Fatal(err)
	}
	f.write(role.ToolchainInputs, string(inputs))
	// The Linux environment's declaration and pins are its trees' identity.
	for _, name := range []string{environment.DeclarationFile, environment.LockFile} {
		data, err := os.ReadFile(filepath.Join(collider, "..", name))
		if err != nil {
			t.Fatal(err)
		}
		f.write(name, string(data))
	}
	f.write(role.PkgConfig+"/sys.pc", "Name: sys\n")
	f.write("tools/lsan-suppressions.txt", "")
	f.write("docs/readme.md", "A product.\n")
	f.write("sys/module.modulemap", "module SysC {}\n")
	f.write("base/Base.swift", "public func base() {}\n")
	f.write("core/Core.swift", "import Base\npublic func core() { base() }\n")
	f.write("core/More.swift", "func more() {}\n")
	f.write("core/table.json", "{}\n")
	f.write("other/Other.swift", "public func other() {}\n")
	f.write("tool/main.swift", "import Core\ncore()\n")
	f.write("core-tests/CoreTests.swift", "import Testing\n@testable import Core\n")
	f.write("other-tests/OtherTests.swift", "import Testing\n@testable import Other\n")
	f.git("init", "-q")
	f.git("add", ".")
	f.declared = Declarations{
		Modules: []Module{
			{Name: "SysC", Kind: SystemLibrary, Path: "sys", PkgConfig: "sys"},
			{Name: "Base", Kind: Library, Public: true, Path: "base"},
			{Name: "Core", Kind: Library, Public: true, Path: "core", Imports: []Import{{Name: "Base"}, Only("SysC", Linux)}},
			{Name: "Other", Kind: Library, Path: "other"},
			{Name: "Tool", Kind: Executable, Path: "tool", Imports: Imports("Core")},
			{Name: "CoreTests", Kind: TestSuite, Path: "core-tests", Imports: Imports("Core", "Tool")},
			{Name: "OtherTests", Kind: TestSuite, Path: "other-tests", Imports: Imports("Other")},
		},
		Products: []Import{{Name: "Core"}},
	}
	return f
}

func (f *fixture) write(path, contents string) {
	f.t.Helper()
	full := filepath.Join(f.root, path)
	if f.restore {
		// Matrix rows edit existing files. Restore exact bytes even if a
		// row fails, including repeated writes to the same declaration.
		original, err := os.ReadFile(full)
		if err != nil {
			f.t.Fatal(err)
		}
		f.t.Cleanup(func() {
			if err := os.WriteFile(full, original, 0o644); err != nil {
				f.t.Fatal(err)
			}
		})
	}
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		f.t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(contents), 0o644); err != nil {
		f.t.Fatal(err)
	}
}

// edit appends to a file of the checkout.
func (f *fixture) edit(path, addition string) {
	f.t.Helper()
	data, err := os.ReadFile(filepath.Join(f.root, path))
	if err != nil {
		f.t.Fatal(err)
	}
	f.write(path, string(data)+addition)
}

// read decodes a JSON file of the checkout.
func (f *fixture) read(path string, value any) {
	f.t.Helper()
	data, err := os.ReadFile(filepath.Join(f.root, path))
	if err != nil {
		f.t.Fatal(err)
	}
	if err := json.Unmarshal(data, value); err != nil {
		f.t.Fatal(err)
	}
}

// store writes a JSON file of the checkout.
func (f *fixture) store(path string, value any) {
	f.t.Helper()
	data, err := json.Marshal(value)
	if err != nil {
		f.t.Fatal(err)
	}
	f.write(path, string(data))
}

// repin declares other bytes of an environment tree, as the lock does
// once the tree's pins change.
func (f *fixture) repin(tree string) {
	f.t.Helper()
	var lock map[string]any
	f.read(environment.LockFile, &lock)
	assembled, ok := lock["assembled"].(map[string]any)[tree].(map[string]any)
	if !ok {
		f.t.Fatalf("the lock declares no %s", tree)
	}
	assembled["digest"] = "sha256:" + strings.Repeat("0", 64)
	f.store(environment.LockFile, lock)
}

func (f *fixture) git(args ...string) {
	f.t.Helper()
	command := exec.Command("git", args...)
	command.Dir = f.root
	if output, err := command.CombinedOutput(); err != nil {
		f.t.Fatalf("git %v: %v: %s", args, err, output)
	}
}

// tasks resolves the declarations into the product's tasks: its tests on
// both roles, and one suite under AddressSanitizer.
func (f *fixture) tasks() []task.Task {
	f.t.Helper()
	graph, err := NewGraph(f.declared)
	if err != nil {
		f.t.Fatal(err)
	}
	linux := func(configuration Configuration) Build {
		return Build{Graph: graph, Configuration: configuration, Role: role.Linux}
	}
	macOS := Build{Graph: graph, Configuration: f.release, Role: role.MacOS}
	return testlane.Tasks(graph, []testlane.Lane{
		{Name: "test.CoreTests.linux", Build: linux(f.release), Suites: []string{"CoreTests"}},
		{Name: "test.OtherTests.linux", Build: linux(f.release), Suites: []string{"OtherTests"}},
		{Name: "sanitize.core.linux", Build: linux(Address), Suites: []string{"CoreTests"}},
		{Name: "test.CoreTests.macos", Build: macOS, Suites: []string{"CoreTests"}},
		{Name: "test.OtherTests.macos", Build: macOS, Suites: []string{"OtherTests"}},
	})
}

// keys derives every key under a model of what the compiler would write.
func (f *fixture) keys(assume plan.Assume) explain.Set {
	f.t.Helper()
	keys, err := plan.Keys(context.Background(), f.root, f.tasks(), assume)
	if err != nil {
		f.t.Fatal(err)
	}
	return keys
}

// compilerInputsUnchanged models an edit the compiler's clients cannot see,
// such as a private function's body: every interface and binary module is
// what it was, and everything else follows its producer's key.
func compilerInputsUnchanged(producer, key, slot string) string {
	if slot == "interface" || slot == "module" || slot == "contract" {
		return plan.EveryOutputFollowsItsKey(producer, "", slot)
	}
	return plan.EveryOutputFollowsItsKey(producer, key, slot)
}

// changed are the tasks whose keys differ, and the tasks only one side has.
func changed(before, after explain.Set) []string {
	var names []string
	for name, record := range before {
		if other, ok := after[name]; !ok || other.Key != record.Key {
			names = append(names, name)
		}
	}
	for name := range after {
		if _, ok := before[name]; !ok {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	return names
}

// expect checks a row: every changed task matches one of reaches, each of
// reaches matches a changed task, and no changed task matches one of
// preserves.
func expect(t *testing.T, row string, names []string, reaches, preserves []string) {
	t.Helper()
	matches := func(name string, patterns []string) bool {
		return slices.ContainsFunc(patterns, func(pattern string) bool {
			ok, err := filepath.Match(pattern, name)
			if err != nil {
				t.Fatal(err)
			}
			return ok
		})
	}
	for _, name := range names {
		if matches(name, preserves) {
			t.Errorf("%s: %s changed, and it must be preserved", row, name)
		} else if !matches(name, reaches) {
			t.Errorf("%s: %s changed, which the row does not expect", row, name)
		}
	}
	for _, pattern := range reaches {
		if !slices.ContainsFunc(names, func(name string) bool { return matches(name, []string{pattern}) }) {
			t.Errorf("%s: nothing matching %s changed; changed: %v", row, pattern, names)
		}
	}
}

func TestFrameworkSandboxDoesNotInvalidateSkia(t *testing.T) {
	f := newFixture(t)
	f.git("update-index", "--add", "--cacheinfo", "160000,"+strings.Repeat("a", 40)+","+skia.Gitlink)
	prebuilt := skia.Prebuilt(skia.Linux)
	resolve := func() explain.Set {
		t.Helper()
		keys, err := plan.Keys(t.Context(), f.root, append(f.tasks(), prebuilt), plan.EveryOutputFollowsItsKey)
		if err != nil {
			t.Fatal(err)
		}
		return keys
	}
	before := resolve()
	f.edit("collider/internal/compile/linux/linux.go", "\n// Compiler mount policy.\n")
	after := resolve()
	compile := "framework.Core.release." + role.Linux
	if before[compile].Key == after[compile].Key || before[prebuilt.Name].Key != after[prebuilt.Name].Key {
		t.Fatal("a compiler mount edit must reach framework compilation alone of the two recipes")
	}
	f.edit("collider/internal/process/command.go", "\n// Shared sandbox implementation.\n")
	if resolve()[prebuilt.Name].Key == after[prebuilt.Name].Key {
		t.Fatal("a change to shared command execution must still reach Skia")
	}
}

func TestInvalidationMatrix(t *testing.T) {
	everything := []string{"*"}
	rows := []struct {
		name            string
		stableInterface bool
		change          func(f *fixture)
		// reaches are patterns the changed keys match, each matched by
		// one at least; preserves are patterns no changed key matches.
		reaches, preserves []string
	}{
		{name: "no change", change: func(*fixture) {}},
		{name: "documentation only", change: func(f *fixture) { f.edit("docs/readme.md", "More.\n") }},
		{
			// The implementation and its library refresh, the programs
			// relink and the tests run again against the changed library,
			// and no client's objects are recompiled.
			name: "private body, compiler inputs unchanged for clients", stableInterface: true,
			change: func(f *fixture) { f.edit("core/Core.swift", "func detail() {}\n") },
			reaches: []string{
				"framework.Core.release.linux-x86_64", "framework.Core.address.linux-x86_64", "framework.Core.release.macos-arm64",
				"framework.Core.library.*", "framework.Tool.release.*", "framework.Tool.address.*",
				"framework.CoreTests.release.*", "framework.CoreTests.address.*",
				"test.CoreTests.*", "sanitize.core.linux",
			},
			preserves: []string{"framework.*.objects.*", "framework.Base.*", "framework.Other*", "test.OtherTests.*", "framework.Core.public.*"},
		},
		{
			// A changed interface or serialized body reaches every
			// compilation that consumes it.
			name:   "public interface",
			change: func(f *fixture) { f.edit("core/Core.swift", "public func more() {}\n") },
			reaches: []string{
				"framework.Core.*", "framework.Tool.*", "framework.CoreTests.*", "test.CoreTests.*", "sanitize.core.linux",
			},
			preserves: []string{"framework.Base.*", "framework.Other*", "test.OtherTests.*", "framework.SysC.*"},
		},
		{
			name:    "test source",
			change:  func(f *fixture) { f.edit("core-tests/CoreTests.swift", "func helper() {}\n") },
			reaches: []string{"framework.CoreTests.objects.*", "framework.CoreTests.release.*", "framework.CoreTests.address.*", "test.CoreTests.*", "sanitize.core.linux"},
			preserves: []string{
				"framework.Core.*", "framework.Base.*", "framework.Tool.*", "framework.Other*", "framework.SysC.*", "test.OtherTests.*",
			},
		},
		{
			// A native dependency's definition reaches the Linux tasks that
			// ask pkg-config about it, and no macOS task: macOS reads none.
			name:   "native dependency",
			change: func(f *fixture) { f.edit(role.PkgConfig+"/sys.pc", "Libs: -lsys\n") },
			reaches: []string{
				"framework.Core.*.linux-x86_64", "framework.Tool.*.linux-x86_64", "framework.CoreTests.*.linux-x86_64",
				"test.CoreTests.linux", "sanitize.core.linux",
			},
			preserves: []string{"*.macos-arm64", "test.*.macos", "framework.Base.*", "framework.Other*", "framework.SysC.*", "test.OtherTests.*"},
		},
		{
			name:      "sanitizer runtime policy",
			change:    func(f *fixture) { f.edit("tools/lsan-suppressions.txt", "leak:known\n") },
			reaches:   []string{"sanitize.core.linux"},
			preserves: []string{"framework.*", "test.*"},
		},
		{
			name:      "lane execution",
			change:    func(f *fixture) { f.edit("collider/internal/testlane/lanes.go", "\n// Edited.\n") },
			reaches:   []string{"test.*", "sanitize.*"},
			preserves: []string{"framework.*"},
		},
		{
			name:      "session assembly",
			change:    func(f *fixture) { f.edit("collider/internal/sessionprefix/install.go", "\n// Edited.\n") },
			reaches:   []string{"test.*", "sanitize.*"},
			preserves: []string{"framework.*"},
		},
		{
			// A compile is what its plan says, so the code that derives the
			// plan reaches a compile only by changing it. The same package
			// links and checks, and its code is those tasks' recipe.
			name: "code that derives a compile's plan, and links",
			change: func(f *fixture) {
				for _, path := range []string{"compile.go", "frontend.go", "toolchain.go", "imports.go", "link.go", "public.go"} {
					f.edit("collider/internal/framework/"+path, "\n// Edited.\n")
				}
			},
			reaches: []string{
				"framework.*.library.*", "framework.Tool.release.*", "framework.Tool.address.*",
				"framework.CoreTests.release.*", "framework.CoreTests.address.*", "framework.OtherTests.release.*", "test.*", "sanitize.*",
			},
			preserves: []string{
				"framework.*.public.*",
				"framework.Base.release.*", "framework.Base.address.*", "framework.Core.release.*", "framework.Core.address.*",
				"framework.Other.release.*", "framework.SysC.*", "framework.*.objects.*",
			},
		},
		{
			// The executor turns every plan into commands and outputs.
			name:    "code that executes a compile's plan",
			change:  func(f *fixture) { f.edit("collider/internal/compile/run.go", "\n// Edited.\n") },
			reaches: everything,
		},
		{
			// Each role's compiles open their own kind of host.
			name:   "code that opens a Mac for a compile",
			change: func(f *fixture) { f.edit("collider/internal/compile/macos/macos.go", "\n// Edited.\n") },
			reaches: []string{
				"*macos*", "framework.*.library.*", "framework.Tool.release.*", "framework.Tool.address.*",
				"framework.CoreTests.release.*", "framework.CoreTests.address.*", "framework.OtherTests.release.*", "test.*", "sanitize.*",
			},
			preserves: []string{
				"framework.*.public.release.linux-x86_64",
				"framework.Base.release.linux-x86_64", "framework.Base.address.linux-x86_64",
				"framework.Core.release.linux-x86_64", "framework.Core.address.linux-x86_64",
				"framework.Other.release.linux-x86_64", "framework.*.objects.release.linux-x86_64", "framework.*.objects.address.linux-x86_64",
			},
		},
		{
			// Go builds a file for one system into no other's Collider.
			name:   "code another system runs",
			change: func(f *fixture) { f.edit("collider/internal/process/container_windows.go", "\n// Edited.\n") },
		},
		{
			// A source that is gone is gone from the plan and the key.
			name: "deleted source",
			change: func(f *fixture) {
				gone := filepath.Join(f.root, "core", "More.swift")
				data, err := os.ReadFile(gone)
				if err != nil {
					f.t.Fatal(err)
				}
				if err := os.Remove(gone); err != nil {
					f.t.Fatal(err)
				}
				f.t.Cleanup(func() {
					if err := os.WriteFile(gone, data, 0o644); err != nil {
						f.t.Fatal(err)
					}
				})
			},
			reaches: []string{
				"framework.Core.*", "framework.Tool.*", "framework.CoreTests.*", "test.CoreTests.*", "sanitize.core.linux",
			},
			preserves: []string{"framework.Base.*", "framework.Other*", "test.OtherTests.*", "framework.SysC.*"},
		},
		{
			// A macro or a preprocessor can read any file beside a module's
			// sources, and no command names it.
			name: "file beside the sources", stableInterface: true,
			change: func(f *fixture) { f.edit("core/table.json", "\n") },
			reaches: []string{
				"framework.Core.release.*", "framework.Core.address.*", "framework.Core.library.*", "framework.Tool.release.*", "framework.Tool.address.*",
				"framework.CoreTests.release.*", "framework.CoreTests.address.*", "test.CoreTests.*", "sanitize.core.linux",
			},
			preserves: []string{"framework.*.objects.*", "framework.Base.*", "framework.Other*", "test.OtherTests.*"},
		},
		{
			// An edge for the linker alone puts nothing on a compile's search
			// path.
			name: "link-only import",
			change: func(f *fixture) {
				f.declared.Modules[3].Imports = []Import{{Name: "Base", Use: LinkOnly}}
			},
			reaches:   []string{"framework.Other.library.*", "framework.OtherTests.release.*", "test.OtherTests.*"},
			preserves: []string{"framework.Other.release.*", "framework.*.objects.*", "framework.Core*", "framework.Base.*", "framework.Tool.*", "test.CoreTests.*", "sanitize.*"},
		},
		{
			// The planner, the catalog, and the declarations are no part of
			// a recipe: they decide which tasks exist and what each is
			// given, and a task's key holds what it was given.
			name: "planner, catalog, and declaration sources",
			change: func(f *fixture) {
				for _, path := range []string{"internal/plan/plan.go", "internal/catalog/catalog.go", "internal/modules/bitmeadow.go", "internal/modules/packages.go", "cmd/collider/main.go"} {
					f.edit(filepath.Join("collider", path), "\n// Edited.\n")
				}
			},
		},
		{
			// The targets each task is for decide what a release requires
			// and never what a task is given.
			name: "hosted selection and task scope",
			change: func(f *fixture) {
				for _, path := range []string{"internal/cijobs/selection.go", "internal/catalog/scopes.go", "internal/task/task.go"} {
					f.edit(filepath.Join("collider", path), "\n// Edited.\n")
				}
			},
		},
		{
			// The planner gives every run its paths, and a compiler writes
			// them into what the run produces. No recipe imports the package
			// that names their directories, and it reaches every task.
			name:    "checkout layout",
			change:  func(f *fixture) { f.edit("collider/internal/layout/layout.go", "\n// Renamed.\n") },
			reaches: everything,
		},
		{
			// A toolchain reaches the role that builds with it: the Linux
			// role's is the tree the lock declares.
			name:      "toolchain",
			change:    func(f *fixture) { f.repin(linuxroot.Swift) },
			reaches:   []string{"*linux*"},
			preserves: []string{"*macos*"},
		},
		{
			// A system header reaches every Linux task that can read it,
			// and what consumes those.
			name:      "native headers",
			change:    func(f *fixture) { f.repin(linuxroot.Native) },
			reaches:   []string{"*linux*"},
			preserves: []string{"*macos*"},
		},
		{
			// A tree reaches the tasks whose roots hold it: what a test
			// starts and loads is in no compiler's root.
			name:      "the tree a test runs in",
			change:    func(f *fixture) { f.repin(linuxroot.Test) },
			reaches:   []string{"test.*.linux", "sanitize.*"},
			preserves: []string{"framework.*", "*macos*"},
		},
		{
			// Nothing the product builds or tests runs under Node, the JDK
			// or an Android SDK component.
			name: "trees no task reads",
			change: func(f *fixture) {
				for _, tree := range []string{linuxroot.Node, linuxroot.Java, linuxroot.AndroidSDK, linuxroot.NDK} {
					f.repin(tree)
				}
			},
		},
		{
			// A root holds no package of the host, so the version the role
			// declares of one reaches only what runs on the host and names
			// it, and the product has no such lane.
			name: "host package",
			change: func(f *fixture) {
				var roles map[string]map[string]any
				f.read("collider/roles.json", &roles)
				packages := roles[role.Linux]["packages"].(map[string]any)
				if len(packages) == 0 {
					f.t.Fatal("the role declares no host package")
				}
				for name := range packages {
					packages[name] = "0"
				}
				f.store("collider/roles.json", roles)
			},
		},
		{
			// What an environment's roots hold is the code that names it,
			// which every recipe that builds a root imports. A compile's
			// plan states its root instead.
			name:      "mount policy",
			change:    func(f *fixture) { f.edit("collider/internal/linuxroot/root.go", "\n// Edited.\n") },
			reaches:   []string{"framework.*.library.*", "framework.Tool.*", "framework.CoreTests.*", "framework.OtherTests.*", "test.*", "sanitize.*"},
			preserves: []string{"framework.*.public.*", "framework.Base.release.*", "framework.Core.release.*", "framework.Core.address.*", "framework.Other.release.*", "framework.*.objects.*"},
		},
		{
			name:      "configuration flags",
			change:    func(f *fixture) { f.release.Swift = append(slices.Clone(f.release.Swift), "-D", "MEASURED") },
			reaches:   []string{"framework.*.release.*", "test.*"},
			preserves: []string{"framework.*.address.*", "sanitize.*"},
		},
		{
			// A Linux-only import changes what Linux reads of the module and
			// nothing macOS reads of it.
			name: "platform-conditional import",
			change: func(f *fixture) {
				f.declared.Modules[3].Imports = []Import{Only("Base", Linux)}
			},
			reaches:   []string{"framework.Other.*linux-x86_64", "framework.Other.library.*linux-x86_64", "framework.OtherTests.*linux-x86_64", "test.OtherTests.linux"},
			preserves: []string{"*macos*", "framework.Core*", "framework.Base.*", "framework.Tool.*", "test.CoreTests.*", "sanitize.*"},
		},
		{
			name: "portable import",
			change: func(f *fixture) {
				f.declared.Modules[3].Imports = Imports("Base")
			},
			reaches:   []string{"framework.Other.*linux-x86_64", "framework.Other.*macos-arm64", "framework.OtherTests.*", "test.OtherTests.*"},
			preserves: []string{"framework.Core*", "framework.Base.*", "framework.Tool.*", "test.CoreTests.*", "sanitize.*"},
		},
		{
			// Policy alone: the check of each public framework that can
			// import the module runs again over the interface it already
			// has. The module's own compile changes with its declaration,
			// and its unchanged interface stops the change there.
			name: "policy alone", stableInterface: true,
			change: func(f *fixture) {
				f.declared.Modules[1].Public = false
			},
			reaches: []string{"framework.Core.public.*", "framework.Base.public.*", "framework.Base.release.*", "framework.Base.address.*", "framework.Base.library.*",
				"framework.Tool.release.*", "framework.Tool.address.*", "framework.CoreTests.release.*", "framework.CoreTests.address.*",
				"framework.Core.library.*", "test.CoreTests.*", "sanitize.core.linux"},
			preserves: []string{"framework.Core.release.*", "framework.Core.address.*", "framework.*.objects.*", "framework.Other*", "test.OtherTests.*"},
		},
		{
			// Ownership is policy over the whole graph. No task is given a
			// module's domain or the targets it may ship on.
			name: "ownership alone",
			change: func(f *fixture) {
				for i := range f.declared.Modules {
					f.declared.Modules[i].Domain = "elsewhere"
					f.declared.Modules[i].Targets = []Platform{Android}
				}
			},
		},
		{
			// A moved module is a different input to its own tasks and to
			// nothing that does not consume them.
			name: "module move",
			change: func(f *fixture) {
				old, moved := filepath.Join(f.root, "other"), filepath.Join(f.root, "moved")
				if err := os.Rename(old, moved); err != nil {
					f.t.Fatal(err)
				}
				f.t.Cleanup(func() {
					if err := os.Rename(moved, old); err != nil {
						f.t.Fatal(err)
					}
				})
				f.declared.Modules[3].Path = "moved"
			},
			reaches:   []string{"framework.Other.*", "framework.OtherTests.*", "test.OtherTests.*"},
			preserves: []string{"framework.Core*", "framework.Base.*", "framework.Tool.*", "framework.SysC.*", "test.CoreTests.*", "sanitize.*"},
		},
	}
	// Materialize and index the recipes once. Rows run serially with their
	// own declarations, and each edited checkout gets a fresh key resolution.
	base := newFixture(t)
	ordinary := base.keys(plan.EveryOutputFollowsItsKey)
	unchanged := base.keys(compilerInputsUnchanged)
	for _, row := range rows {
		t.Run(row.name, func(t *testing.T) {
			f := *base
			f.t, f.restore = t, true
			f.declared.Modules = slices.Clone(base.declared.Modules)
			before, assume := ordinary, plan.EveryOutputFollowsItsKey
			if row.stableInterface {
				before, assume = unchanged, compilerInputsUnchanged
			}
			row.change(&f)
			expect(t, row.name, changed(before, f.keys(assume)), row.reaches, row.preserves)
		})
	}
}

// A module that compiles upstream code in place reads its submodule's
// working tree. An edit in the directory it includes from reaches the
// module and what consumes it, an edit elsewhere in the submodule reaches
// nothing, and a submodule that is not checked out resolves no key.
func TestIncludedCheckoutIsKeyed(t *testing.T) {
	f := newFixture(t)
	f.write("bridge/include/Bridge.h", "void bridge(void);\n")
	f.write("bridge/Bridge.c", "#include \"upstream.c\"\n")
	f.git("add", "bridge")
	f.write("upstream/public/upstream.c", "void bridge(void) {}\n")
	f.write("upstream/tools/tool.c", "int main(void) { return 0; }\n")
	for _, args := range [][]string{{"init", "-q"}, {"add", "."}} {
		command := exec.Command("git", args...)
		command.Dir = filepath.Join(f.root, "upstream")
		if output, err := command.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, output)
		}
	}
	f.git("update-index", "--add", "--cacheinfo", "160000,"+strings.Repeat("b", 40)+",upstream")
	f.declared.Modules = append(slices.Clone(f.declared.Modules),
		Module{Name: "Bridge", Kind: CLibrary, Path: "bridge", Checkout: Checkout{Submodule: "upstream", Directory: "public"}})
	f.declared.Modules[3].Imports = Imports("Bridge")

	before := f.keys(plan.EveryOutputFollowsItsKey)
	f.edit("upstream/tools/tool.c", "// A receiver.\n")
	if names := changed(before, f.keys(plan.EveryOutputFollowsItsKey)); len(names) > 0 {
		t.Errorf("an edit outside the included directory changed %v", names)
	}
	f.edit("upstream/public/upstream.c", "void more(void) {}\n")
	expect(t, "included checkout", changed(before, f.keys(plan.EveryOutputFollowsItsKey)),
		[]string{"framework.Bridge.*", "framework.Other.*", "framework.OtherTests.*", "test.OtherTests.*"},
		[]string{"framework.Core*", "framework.Base.*", "framework.Tool.*", "framework.SysC.*", "test.CoreTests.*", "sanitize.*"})

	if err := os.RemoveAll(filepath.Join(f.root, "upstream", ".git")); err != nil {
		t.Fatal(err)
	}
	_, err := plan.Keys(t.Context(), f.root, f.tasks(), plan.EveryOutputFollowsItsKey)
	if err == nil || !strings.Contains(err.Error(), "Bridge: upstream is not checked out") {
		t.Errorf("a missing checkout resolved keys: %v", err)
	}
}

// A key is derived from the description its run is given: two resolutions
// of the same declarations agree on every key, wherever they run.
func TestResolutionsAgree(t *testing.T) {
	f := newFixture(t)
	first := f.keys(plan.EveryOutputFollowsItsKey)
	if names := changed(first, f.keys(plan.EveryOutputFollowsItsKey)); len(names) > 0 {
		t.Fatalf("a second resolution changed %v", names)
	}
	for name, record := range first {
		if strings.Contains(string(record.Inputs), f.root) {
			t.Errorf("%s's key holds the checkout's path:\n%s", name, record.Inputs)
		}
	}
}
