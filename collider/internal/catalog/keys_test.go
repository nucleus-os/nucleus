package catalog

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/modules"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webcompiler"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webframework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webgraphics"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webkitbindings"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webport"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webrender"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webruntime"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/websdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webskia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webthreads"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/windispatch"
)

func localClosure(products []task.Task, patterns ...string) []task.Task {
	wanted := map[string]bool{}
	for _, pattern := range patterns {
		wanted[pattern] = true
	}
	for _, product := range slices.Backward(products) {
		if wanted[product.Name] {
			for _, need := range product.Needs {
				wanted[need] = true
			}
		}
	}
	return slices.DeleteFunc(products, func(p task.Task) bool { return !wanted[p.Name] })
}

func TestBrowserCrossBuildSelectionAndReuse(t *testing.T) {
	selectWeb := func(patterns ...string) []task.Task {
		return slices.DeleteFunc(localClosure(Local(framework.Release, patterns), patterns...), func(p task.Task) bool {
			return !strings.HasPrefix(p.Name, "web.")
		})
	}
	for _, product := range Local(framework.Release, []string{"*", "web.*"}) {
		if strings.HasPrefix(product.Name, "web.threads.") {
			t.Fatal("wildcard selected threaded browser toolchain")
		}
	}
	control := selectWeb(webthreads.Control)
	if len(control) != 1 || control[0].Name != webthreads.Control {
		t.Fatal("pthread control pulled in the Swift runtime")
	}
	graphics := selectWeb(webgraphics.Name)
	var names []string
	for _, product := range graphics {
		names = append(names, product.Name)
	}
	slices.Sort(names)
	want := []string{webcompiler.Name, webport.Name, websdk.Name, webskia.Name, webgraphics.Name}
	slices.Sort(want)
	if !slices.Equal(names, want) || graphics[len(graphics)-1].Hardware == "" {
		t.Fatalf("unexpected worker graphics closure: %v", names)
	}
	application := selectWeb(webapp.WorkerCheck)
	names = nil
	for _, product := range application {
		names = append(names, product.Name)
	}
	slices.Sort(names)
	want = []string{webcompiler.Name, webport.Name, websdk.Name, webskia.Name,
		webframework.Frameworks, webkitbindings.Name, webframework.Host,
		webrender.Name, webapp.WorkerClient, webapp.WorkerCheck}
	slices.Sort(want)
	if !slices.Equal(names, want) || application[len(application)-1].Hardware == "" {
		t.Fatalf("unexpected worker application closure: %v", names)
	}
	for _, name := range []string{webapp.Progress, webapp.Measure} {
		tasks := selectWeb(name)
		last := tasks[len(tasks)-1]
		if last.Name != name || last.Hardware == "" || last.Measures != (name == webapp.Measure) ||
			!slices.Equal(last.Needs, []string{webapp.WorkerClient}) {
			t.Fatalf("wrong worker probe selection for %s", name)
		}
	}
	startup := selectWeb("web.threads.startup")
	if len(startup) == 0 || !startup[len(startup)-1].Measures ||
		!slices.Equal(startup[len(startup)-1].Needs, []string{webapp.Distribution}) {
		t.Fatal("physical startup measurement must consume the packaged Web SDK")
	}
	for _, name := range []string{webthreads.Swift, webthreads.Snapshot, "web.distribution", "sdk.package.web"} {
		runtimes := 0
		for _, product := range selectWeb(name) {
			if product.Name == websdk.Name {
				runtimes++
			}
		}
		if runtimes != 1 {
			t.Fatalf("%s resolved %d Swift runtimes", name, runtimes)
		}
	}
	kit := selectWeb(webkitbindings.Name)
	if len(kit) != 3 || kit[0].Name != webcompiler.Name || kit[1].Name != websdk.Name || kit[2].Name != webkitbindings.Name {
		t.Fatal("bindings must share the runtime compiler")
	}
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	products := selectWeb(websdk.Name, webkitbindings.Name, webport.Name, webruntime.Name)
	if len(products) != 5 {
		t.Fatal("expected one task per browser product")
	}
	// Exercise the actual consumer keys without installing LLVM 22 on
	// every test host. Vary the producer input and its output separately.
	resolve := func(version string, assume plan.Assume) explain.Set {
		products[1].Inputs = func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{version}}, nil
		}
		keys, err := plan.Keys(t.Context(), workspace, products, assume)
		if err != nil {
			t.Fatal(err)
		}
		return keys
	}
	original := resolve("first", plan.EveryOutputFollowsItsKey)
	next := resolve("next", plan.EveryOutputFollowsItsKey)
	if names := changed(original, next); !slices.Equal(names, []string{webkitbindings.Name, websdk.Name}) {
		t.Fatalf("changed SDK bytes reached %v", names)
	}
	same := resolve("next", func(producer, key, slot string) string {
		return plan.EveryOutputFollowsItsKey(producer, original[producer].Key, slot)
	})
	if names := changed(original, same); !slices.Equal(names, []string{websdk.Name}) {
		t.Fatalf("unchanged SDK bytes reached %v", names)
	}
}

func TestLayoutControlsRequireExactLocalReleaseSelection(t *testing.T) {
	selected := func(tasks []task.Task) []string {
		var names []string
		for _, candidate := range tasks {
			if strings.HasPrefix(candidate.Name, "layout-reference.") || strings.HasPrefix(candidate.Name, "benchmark.layout.") ||
				strings.HasPrefix(candidate.Name, "layout.retained.") || strings.HasPrefix(candidate.Name, "layout.diagnose.") ||
				strings.HasPrefix(candidate.Name, "benchmark.layout-solve.") || strings.HasPrefix(candidate.Name, "layout.solve.") ||
				strings.HasPrefix(candidate.Name, "benchmark.layout-views.") || strings.HasPrefix(candidate.Name, "layout.views.") ||
				strings.HasPrefix(candidate.Name, "benchmark.layout-workloads.") || strings.HasPrefix(candidate.Name, "layout.opportunities.") {
				names = append(names, candidate.Name)
			}
		}
		return names
	}
	for _, tasks := range [][]task.Task{
		Tasks(framework.Release),
		Local(framework.Release, []string{"*", "benchmark.*", "layout-reference.*"}),
		Local(framework.Debug, []string{"benchmark.layout." + role.Linux, "benchmark.layout-workloads." + role.Linux, "layout.solve." + role.Linux, "layout.views." + role.Linux}),
		Local(framework.Release, []string{"layout.views." + role.MacOS, "layout.opportunities." + role.MacOS}),
	} {
		if got := selected(tasks); len(got) != 0 {
			t.Errorf("unrequested layout toolchains: %v", got)
		}
	}
	for _, owner := range []string{role.Linux, role.MacOS} {
		check := "layout.diagnose." + owner
		views := "benchmark.layout-workloads." + owner
		shipped := framework.Release.Name
		if owner == role.Linux {
			shipped = framework.Deployed.Name
		}
		tasks := Local(framework.Release, []string{views})
		if got := selected(tasks); !slices.Equal(got, []string{"layout-reference.shaping." + owner, check, views}) {
			t.Errorf("%s unexpectedly selected %v", views, got)
		}
		for _, candidate := range tasks {
			if candidate.Name == views {
				for _, input := range candidate.Needs {
					if input != check && !strings.HasSuffix(input, "."+shipped+"."+owner) {
						t.Errorf("timed driver can load instrumented product %s", input)
					}
				}
			}
		}
		target := "benchmark.layout." + owner
		got := selected(Local(framework.Release, []string{target}))
		want := []string{"layout-reference.taffy." + owner, "layout-reference.starlight." + owner, "layout-reference.yoga." + owner}
		want = append(want, "layout-reference.bindings."+owner, "layout-reference.shaping."+owner)
		if owner == role.Linux {
			want = append(want, "layout-reference.chromium."+owner)
		}
		want = append(want, target)
		if !slices.Equal(got, want) {
			t.Errorf("%s selected %v, want %v", target, got, want)
		}
		report := "layout.retained." + owner
		if got := selected(Local(framework.Release, []string{report})); !slices.Equal(got, append(slices.Clone(want), report)) {
			t.Errorf("%s must reuse the live view lane alone, selected %v", report, got)
		}
		if owner == role.Linux {
			joined := "layout.opportunities." + owner
			selection := selected(Local(framework.Release, []string{joined}))
			for _, required := range []string{joined, check, report, "layout.views." + owner, "layout.solve." + owner} {
				if !slices.Contains(selection, required) {
					t.Errorf("%s missing %s", joined, required)
				}
			}
			target := "layout.views." + owner
			expected := slices.Clone(want[3 : len(want)-1])
			for _, engine := range []string{"taffy", "starlight", "yoga"} {
				expected = append(expected, "layout-reference.adapter."+engine+"."+owner)
			}
			expected = append(expected, "benchmark.layout-views."+owner, target)
			if got := selected(Local(framework.Release, []string{target})); !slices.Equal(got, expected) {
				t.Errorf("%s selected %v, want %v", target, got, expected)
			}
		}
		solve := "benchmark.layout-solve." + owner
		report = "layout.solve." + owner
		want[len(want)-1] = solve
		tasks = Local(framework.Release, []string{report})
		if got := selected(tasks); !slices.Equal(got, append(want, report)) {
			t.Errorf("%s must use independently matched controls, selected %v", report, got)
		}
		for _, candidate := range tasks {
			if candidate.Name != solve {
				continue
			}
			for _, input := range candidate.Needs {
				if strings.HasPrefix(input, "framework.") && !strings.HasSuffix(input, ".layout-solve."+owner) {
					t.Errorf("split measurement mixed configurations: %s", input)
				}
			}
		}
	}
}

// Deriving the real keys exercises the Swift frontend lowering in each
// instrumented configuration, which the hosted release graph omits.
func TestLayoutControlKeys(t *testing.T) {
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	// Select the Swift drivers alone. Resolving the reference engines
	// would require their local toolchains on every test host.
	products := Local(framework.Release, []string{
		"layout.opportunities." + role.Linux, "layout.diagnose." + role.MacOS,
	})
	roots := []string{"framework.LayoutBenchmarks.layout-views." + role.Linux}
	for _, owner := range []string{role.Linux, role.MacOS} {
		for _, config := range []string{"layout-solve", "layout-diagnostics", "layout-phases"} {
			roots = append(roots, "framework.LayoutBenchmarks."+config+"."+owner)
		}
	}
	keys, err := plan.Keys(t.Context(), workspace, localClosure(products, roots...), plan.EveryOutputFollowsItsKey)
	if err != nil {
		t.Fatal(err)
	}
	for _, root := range roots {
		if _, ok := keys[root]; !ok {
			t.Errorf("missing control %s", root)
		}
	}
}

func TestWindowsDispatchRequiresExplicitLocalSelection(t *testing.T) {
	matches := func(candidate task.Task) bool { return candidate.Name == windispatch.Desktop }
	if slices.ContainsFunc(Tasks(framework.Release), matches) ||
		slices.ContainsFunc(Local(framework.Release, []string{"*", "dispatch.*"}), matches) {
		t.Errorf("%s selected without its name", windispatch.Desktop)
	}
	if !slices.ContainsFunc(Local(framework.Release, []string{windispatch.Desktop}), matches) {
		t.Errorf("%s not selected by its name", windispatch.Desktop)
	}
}

// withRelease adds the tasks a delivery joins every platform with.
func withRelease(tasks []task.Task) []task.Task {
	return append(tasks, Assembly(Platforms, nil)...)
}

// keys derives every key of the catalog of declared in this checkout.
func keys(t *testing.T, ctx context.Context, declared framework.Declarations) explain.Set {
	t.Helper()
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	graph, err := framework.NewGraph(declared)
	if err != nil {
		t.Fatal(err)
	}
	derived, err := plan.Keys(ctx, workspace, withRelease(From(graph, framework.Release)), plan.EveryOutputFollowsItsKey)
	if err != nil {
		t.Fatal(err)
	}
	return derived
}

func changed(before, after explain.Set) []string {
	var names []string
	for name, record := range before {
		if after[name].Key != record.Key {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	return names
}

// importing returns the declarations with one more import on the module
// at index.
func importing(declared framework.Declarations, index int, imported framework.Import) framework.Declarations {
	declared.Modules = slices.Clone(declared.Modules)
	declared.Modules[index].Imports = append(slices.Clone(declared.Modules[index].Imports), imported)
	return declared
}

// The lanes' build gives a compile the arguments its key holds, so what the
// compile was at another commit can be found from that commit's sources.
func checkCompileArguments(t *testing.T, derived explain.Set) {
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	baseline, err := role.Load(workspace)
	if err != nil {
		t.Fatal(err)
	}
	graph := Graph()
	builds := map[string]framework.Build{}
	for _, lane := range Lanes(graph, framework.Release, skia.Prebuilt(skia.Linux).Name, skia.Prebuilt(skia.MacOS).Name) {
		if lane.Build.Configuration.Name == framework.Release.Name {
			builds[lane.Build.Role] = lane.Build
		}
	}
	compared := map[string]int{}
	for owner, build := range builds {
		for _, module := range graph.Modules {
			if module.Package != "" {
				continue
			}
			name := build.CompileTask(module.Name)
			if module.Kind == framework.TestSuite || module.Kind == framework.Executable {
				name = build.CompileTask(module.Name + ".objects")
			}
			record, ok := derived[name]
			if !ok {
				continue
			}
			var inputs identity.Inputs
			if err := json.Unmarshal(record.Inputs, &inputs); err != nil {
				t.Fatal(err)
			}
			arguments, err := build.CompileArguments(baseline, module, inputs.Sources, func(path string) ([]byte, error) {
				return os.ReadFile(filepath.Join(workspace, path))
			})
			if err != nil || !slices.Equal(arguments, inputs.Arguments) {
				t.Errorf("%s keys on %.300s, and its sources give %.300s (%v)", name, inputs.Arguments, arguments, err)
			}
			compared[owner]++
		}
	}
	if compared[role.Linux] < 50 || compared[role.MacOS] < 50 {
		t.Errorf("compared %v compiles", compared)
	}
}

// The whole catalog resolves from the declarations alone, whatever the
// store holds: every task's key derives, each from producers declared
// before it and named among its needs, and no key holds the declarations'
// or the planner's sources.
func TestCatalogKeys(t *testing.T) {
	// Only declarations vary between the edits. Read the same checkout
	// throughout, but take a fresh snapshot for the repeatability check.
	ctx := identity.WithSnapshot(t.Context())
	declared := modules.Declared()
	derived := keys(t, ctx, declared)
	for name, record := range derived {
		excluded := []string{"collider/internal/modules/", "collider/internal/catalog/", "collider/internal/plan/", "collider/cmd/"}
		for _, outside := range excluded {
			if strings.Contains(string(record.Inputs), outside) {
				t.Errorf("%s's key reads %s", name, outside)
			}
		}
	}
	t.Run("Repeat", func(t *testing.T) {
		again := keys(t, t.Context(), modules.Declared())
		if names := changed(derived, again); len(names) > 0 || len(derived) != len(again) {
			t.Errorf("a second resolution changed %v (%d tasks then %d)", names, len(derived), len(again))
		}
	})
	t.Run("Declarations", func(t *testing.T) {
		checkDeclarations(t, ctx, declared, derived)
	})
	t.Run("Ownership", func(t *testing.T) {
		checkOwnership(t, ctx, declared, derived)
	})
	t.Run("IndependentEdits", func(t *testing.T) {
		checkIndependentEdits(t, derived)
	})
	t.Run("Environment", func(t *testing.T) {
		checkEnvironment(t, derived)
	})
	t.Run("CompileArguments", func(t *testing.T) {
		checkCompileArguments(t, derived)
	})
	t.Run("SDKPolicy", func(t *testing.T) {
		workspace, err := filepath.Abs("../../..")
		if err != nil {
			t.Fatal(err)
		}
		edited := sdkConfiguration
		edited.PackageOptimization = nil
		after, err := plan.Keys(ctx, workspace, withRelease(fromConfigurations(Graph(), framework.Release, edited)), plan.EveryOutputFollowsItsKey)
		if err != nil {
			t.Fatal(err)
		}
		names := changed(derived, after)
		t.Logf("changed %d of %d task keys", len(names), len(derived))
		for _, name := range names {
			switch name {
			case "sdk.release", "sdk.resolution", "sdk.docs", "sdk.symbols.macos-arm64", "sdk.symbols.linux-x86_64", "sdk.symbols.windows-x86_64", "sdk.package.macos", "sdk.slice.macos", "sdk.release-check.macos-arm64", "sdk.surface.macos-arm64",
				"sdk.package.linux", "sdk.slice.linux", "sdk.release-check.linux-x86_64", "sdk.surface.linux-x86_64",
				"sdk.slice.windows", "sdk.surface.windows-x86_64", "sdk.release-check.windows-x86_64", "sdk.package.windows",
				"test.mac-display.macos-arm64":
			default:
				if !strings.Contains(name, ".sdk.") {
					t.Errorf("the edit reached %s", name)
				}
			}
		}
		for _, name := range []string{"framework.Bitmeadow.sdk.macos-arm64", "sdk.slice.macos", "sdk.package.macos", "sdk.slice.linux", "sdk.release"} {
			if !slices.Contains(names, name) {
				t.Errorf("the edit missed %s", name)
			}
		}
	})
}

// Ownership is policy the declarations enforce on the whole graph before any
// task exists. No task reads a module's domain or the targets it may ship
// on, so changing both for every module changes no key.
func checkOwnership(t *testing.T, ctx context.Context, declared framework.Declarations, before explain.Set) {
	declared.Modules = slices.Clone(declared.Modules)
	for i, module := range declared.Modules {
		if module.Package == "" {
			declared.Modules[i].Domain = "elsewhere"
			declared.Modules[i].Targets = []framework.Platform{framework.Android}
		}
	}
	after := keys(t, ctx, declared)
	if names := changed(before, after); len(names) > 0 || len(after) != len(before) {
		t.Errorf("ownership changed %d of %d task keys (%d after), first %v", len(names), len(before), len(after), names[:min(len(names), 8)])
	}
}

// A declaration reaches the tasks that read it. An import of the Wayland
// wire module on Linux alone, by a module every platform builds, changes
// Linux keys above that module and leaves macOS, Android, and unrelated
// Linux frameworks as they were; an import on every platform changes the
// module everywhere, and with it the package Android builds.
func checkDeclarations(t *testing.T, ctx context.Context, declared framework.Declarations, before explain.Set) {
	// Both desktops and Android consume the renderer. Portable rendering
	// contracts reject conditional imports before key resolution.
	name, wayland := "Renderer", "WaylandWire"
	subject := slices.IndexFunc(declared.Modules, func(m framework.Module) bool { return m.Name == name })
	if subject < 0 {
		t.Fatal("missing shared renderer")
	}
	compiled := func(module, owner string) string { return "framework." + module + ".release." + owner }

	isolated := changed(before, keys(t, ctx, importing(declared, subject, framework.Only(wayland, framework.Linux))))
	if !slices.Contains(isolated, compiled(name, role.Linux)) {
		t.Errorf("a Linux import by %s left its Linux compile's key unchanged; changed: %v", name, isolated)
	}
	for _, task := range isolated {
		if strings.HasSuffix(task, role.MacOS) || strings.HasPrefix(task, "android.") || task == "sdk.slice.macos" || strings.HasPrefix(task, "wasm.") {
			t.Errorf("a Linux import by %s changed %s", name, task)
		}
	}
	for _, unrelated := range []string{compiled(wayland, role.Linux), compiled("BitmeadowGraphics", role.Linux), "framework.WaylandWire.library.release." + role.Linux} {
		if _, ok := before[unrelated]; !ok {
			t.Fatalf("the catalog has no %s", unrelated)
		}
		if slices.Contains(isolated, unrelated) {
			t.Errorf("a Linux import by %s changed %s, which does not read it", name, unrelated)
		}
	}

	everywhere := changed(before, keys(t, ctx, importing(declared, subject, framework.Import{Name: "BitmeadowInput"})))
	for _, reached := range []string{compiled(name, role.Linux), compiled(name, role.MacOS), "android.host"} {
		if !slices.Contains(everywhere, reached) {
			t.Errorf("an import by %s on every platform left %s unchanged", name, reached)
		}
	}
	for _, unrelated := range []string{compiled("WaylandWire", role.Linux), compiled("BitmeadowGraphics", role.MacOS)} {
		if slices.Contains(everywhere, unrelated) {
			t.Errorf("an import by %s changed %s, which does not read it", name, unrelated)
		}
	}
}
