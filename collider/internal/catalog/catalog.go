// Package catalog assembles every task Collider can resolve, producers before
// their consumers.
package catalog

import (
	"fmt"
	"reflect"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/android"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidjni"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidrelease"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidsmoke"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/applemodule"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/applesdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cef"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cxxinterop"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/devruntime"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/generated"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/hermes"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/layoutbench"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/layoutreport"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxsdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/mobileprobe"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/modules"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/nitro"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/release"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/slang"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/spirv"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/surface"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftjava"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swifttesting"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/testlane"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/tracy"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/vulkan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wasm"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wasm/bindings"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wasm/check"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wayland"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webcheck"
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
	"github.com/bitmeadowhq/bitmeadow/collider/internal/windowsapi"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/windowssdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winfixture"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winproton"
)

// Generators are the generators whose trees the checkout commits.
var Generators = []generated.Generator{
	{Name: "vulkan", Producer: "vulkan.generate", Roots: []string{vulkan.Bindings}},
	{Name: "wayland", Producer: "wayland.generate", Roots: wayland.Roots},
	{Name: "swift-cxx-interop", Producer: "swift-cxx-interop.generate", Roots: []string{cxxinterop.Root}},
	{Name: "windows", Producer: "windows.generate", Roots: windowsapi.Outputs()},
	{Name: "gpu-view-shaders", Producer: "gpu-view-shaders.generate", Role: role.Linux, Roots: []string{spirv.GPUView.Output}},
	{Name: "composition-shaders", Producer: "composition-shaders.generate", Role: role.Linux, Roots: []string{spirv.Composition.Output}},
	{Name: "browser-composition-shaders", Producer: "browser-composition-shaders.generate", Role: role.Linux, Roots: []string{spirv.BrowserComposition.Output}},
}

// StressTests identifies exhaustive cases by their runner filter. The full
// lane always includes them. Only local change selection consults this list.
func StressTests(lane string) []string {
	if strings.HasPrefix(lane, "test.FrameExecutionTests.") {
		return []string{"FrameStoresTests/aFrameShowsItsSceneWhateverItsImagesDo"}
	}
	return nil
}

// Graph is the graph of the checkout's declarations. They are constants,
// so an error in them is a programming error the catalog's tests catch.
func Graph() framework.Graph {
	if err := modules.Place(modules.Owners); err != nil {
		panic(err)
	}
	graph, err := framework.NewGraph(modules.Declared())
	if err != nil {
		panic(err)
	}
	if err := modules.Validate(graph); err != nil {
		panic(err)
	}
	return graph
}

// Tasks returns the catalog of the checkout's declarations in dependency
// order, with the test lanes and the default development runtime built in
// test: Release, which CI publishes, or Debug for a developer debugging
// locally.
func Tasks(test framework.Configuration) []task.Task { return From(Graph(), test) }

// Local includes experiments only by exact name. Wildcards
// and hosted plans must not require their additional toolchains.
func Local(test framework.Configuration, patterns []string) []task.Task {
	graph := Graph()
	tasks := From(graph, test)
	if test.Name == framework.Release.Name {
		tasks = append(tasks, Assembly(Platforms, nil)...)
	}
	local := []task.Task{windispatch.Task(), swifttesting.Task()}
	for _, destination := range []macroot.Mobile{macroot.Device, macroot.Simulator} {
		prebuilt := skia.Prebuilt(skia.Mobile(destination))
		target := framework.IOS
		if destination == macroot.Simulator {
			target = framework.IOSSimulator
		}
		build := framework.Build{Graph: graph, Configuration: sdkConfiguration, Role: role.MacOS, Target: target, Skia: prebuilt.Name}
		bundle := mobileprobe.Bundle(destination, build.ProductTask("MobileProbe"))
		steps := append([]task.Task{prebuilt}, build.Tasks(append([]string{"MobileProbe"}, applesdk.MobileProducts...))...)
		steps = append(steps, applesdk.MobileArchive(build, destination))
		steps = append(steps, bundle)
		if destination == macroot.Simulator {
			steps = append(steps, mobileprobe.Simulators(bundle.Name)...)
		}
		for _, step := range steps {
			step.Target = destination.Name
			step.Scope = task.Scope{Targets: []string{destination.Name}}
			local = append(local, step)
		}
	}
	local = append(local, applesdk.MobilePackage(graph))
	// The cross-build makes Windows programs; Windows test suites build on
	// the role's own runner, where Swift Testing is.
	local = Merge(local, Windows(graph).Tasks(slices.DeleteFunc(graph.Roots(framework.Windows), func(root string) bool {
		return graph.Module(root).Kind == framework.TestSuite
	})))
	windowsSDK := Windows(graph)
	windowsSDK.Configuration = sdkConfiguration
	local = Merge(local, windowsSDK.Tasks(sdk.Products(graph, framework.Windows)))
	local = append(local, surface.Report(windowsSDK), surface.Symbols(windowsSDK),
		windowssdk.Slice(windowsSDK, "sdk.slice.windows.linux-x86_64", windowsSDK.Skia))
	// The Windows host on the tests' GPU under Proton. The fixture checks
	// itself and exits 0 only once its check passed and the application
	// shut down: a click through the system's input queue reaches its
	// button, and its window resizes live, minimizes and restores, at a
	// scale of 1 and of 1.5, and its scenes show the user's light or dark
	// choice and accent, and follow a change of them, and text copied in
	// either direction arrives as the other side writes it. A view the
	// application draws on a device of its own shows in the window, and
	// again after the window loses its device.
	local = append(local, testlane.ProtonLane{
		Name: "test.windows-host.proton." + role.Linux, Build: Windows(graph),
		Executable: "WindowsHostFixtureApp", Seconds: 120,
		Runs: []testlane.ProtonRun{
			{Name: "press", Args: []string{"--press-check"}},
			{Name: "presentation", Args: []string{"--presentation-check"}},
			{Name: "presentation-144dpi", Args: []string{"--presentation-check"}, Settings: []winproton.Setting{winproton.DPI(144)}},
			{Name: "clipboard", Args: []string{"--clipboard-check"}},
			{Name: "composition", Args: []string{"--composition-check"}},
			{Name: "accessibility", Args: []string{"--accessibility-check"}},
			{Name: "accessibility-144dpi", Args: []string{"--accessibility-check"}, Settings: []winproton.Setting{winproton.DPI(144)}},
			{Name: "drop", Args: []string{"--drop-check"}},
			{Name: "scroll", Args: []string{"--scroll-check"}},
			{Name: "appearance", Args: []string{"--appearance-check"}, Settings: []winproton.Setting{
				{Key: `Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`, Name: "AppsUseLightTheme", Value: 0},
				// Settings' orange, #FF8C00, as Windows stores it.
				{Key: `Software\Microsoft\Windows\DWM`, Name: "AccentColor", Value: 0xFF008CFF},
			}},
			{Name: "retained", Args: []string{"--retained-check"}},
			{Name: "recovery", Args: []string{"--recovery-check"}},
			{Name: "gpu-view", Args: []string{"--gpu-view-check"}},
		},
	}.Task())
	// GPUView on the tests' GPU: the window's renderer composes images an
	// application draws on a device of its own.
	windowsTests := Windows(graph)
	windowsTests.Configuration = framework.WindowsTests()
	local = Merge(local, windowsTests.Tasks([]string{"WindowsGPUViewTests"}))
	local = append(local, testlane.ProtonLane{
		Name: "test.gpu-view.proton." + role.Linux, Build: windowsTests,
		Executable: "WindowsGPUViewTests", Suite: true, Seconds: 120,
		Runs: []testlane.ProtonRun{{Name: "suite"}},
	}.Task())
	if test.Name == framework.Release.Name {
		applemodule.Attach(tasks, framework.Build{Graph: graph, Role: role.MacOS, Configuration: test})
		for _, owner := range []string{role.Linux, role.MacOS} {
			build := framework.Build{Graph: graph, Role: owner, Configuration: test}
			if owner == role.Linux {
				build.Skia = skia.Prebuilt(skia.Linux).Name
			}
			local = Merge(local, layoutbench.Tasks(build))
			local = Merge(local, layoutbench.PolicyTasks(build))
			if owner == role.Linux {
				local = append(local, layoutbench.ViewTasks(build)...)
				local = append(local, layoutreport.Views(owner))
			}
			opportunities := owner == role.Linux && slices.Contains(patterns, "layout.opportunities."+owner)
			if opportunities || slices.Contains(patterns, "layout.diagnose."+owner) || slices.Contains(patterns, "benchmark.layout-workloads."+owner) {
				local = Merge(local, layoutbench.WorkloadTasks(build))
			}
			local = append(local, layoutreport.Retained(owner), layoutreport.Solver(owner))
			if opportunities {
				local = append(local, layoutreport.Opportunities(owner, local))
			}
		}
	}
	if test.Name == framework.Release.Name {
		local = Merge(local, deployedTests(graph, patterns))
		// collider run --profile builds these runtimes.
		traced, err := devruntime.Tasks(graph, devruntime.Selection{Tracy: true}, skia.Prebuilt(skia.Linux).Name)
		if err != nil {
			panic(err)
		}
		local = Merge(local, traced)
	}
	if slices.ContainsFunc(patterns, func(pattern string) bool { return strings.HasPrefix(pattern, "web.") }) {
		web := webframework.Resolve(modules.Declared())
		local = append(local, webthreads.Probe(webthreads.Control, web), webthreads.Probe(webthreads.Swift, web),
			webthreads.Probe(webthreads.Snapshot, web), webgraphics.Task(web))
		local = append(local, webapp.WorkerTasks(web)...)
		local = append(local, webcheck.Startup())
	}
	wanted := map[string]bool{}
	for _, name := range patterns {
		wanted[name] = true
	}
	// Local recipes are listed in dependency order.
	for _, candidate := range slices.Backward(local) {
		if wanted[candidate.Name] {
			for _, need := range candidate.Needs {
				wanted[need] = true
			}
		}
	}
	for _, candidate := range local {
		if wanted[candidate.Name] {
			tasks = Merge(tasks, []task.Task{candidate})
		}
	}
	return tasks
}

// Windows builds the Windows roots on the Linux host from the trees wincross
// holds. They are the user's own under Microsoft's license, so the builds
// are local experiments that only a host holding them plans. They link the
// Skia the Windows role builds.
func Windows(graph framework.Graph) framework.Build {
	return framework.Build{
		Graph: graph, Role: role.Linux, Target: framework.Windows, Configuration: framework.Deployed,
		Skia: skia.Prebuilt(skia.Windows).Name,
	}
}

// From returns the catalog of graph. The catalog is where declarations are
// resolved: each recipe is handed the graph and describes, for each task,
// what that task reads of it, so no recipe holds the declarations and a
// task's key changes exactly when its own description does.
func From(graph framework.Graph, test framework.Configuration) []task.Task {
	return fromConfigurations(graph, test, sdkConfiguration)
}

func fromConfigurations(graph framework.Graph, test framework.Configuration, sdkBuild framework.Configuration) []task.Task {
	linuxPrebuilt := skia.Prebuilt(skia.Linux)
	macOSPrebuilt := skia.Prebuilt(skia.MacOS)
	androidPrebuilt := skia.Prebuilt(skia.Android)
	windowsPrebuilt := skia.Prebuilt(skia.Windows)
	macOSSlice := release.Slice{Owner: role.MacOS, Task: "sdk.slice.macos", Platform: sdk.MacOS}
	linuxSlice := release.Slice{Owner: role.Linux, Task: "sdk.slice.linux", Platform: sdk.Linux}
	windowsSlice := release.Slice{Owner: role.Windows, Task: "sdk.slice.windows", Platform: sdk.Windows}

	tasks := []task.Task{
		slang.Compiler(),
		linuxPrebuilt,
		macOSPrebuilt,
		androidPrebuilt,
		windowsPrebuilt,
		hermes.Build(hermes.Linux, hermes.Release),
		hermes.Build(hermes.MacOS, hermes.Release),
		hermes.Build(hermes.Linux, hermes.Development),
		hermes.Build(hermes.MacOS, hermes.Development),
		hermes.Consumer(hermes.Linux, hermes.Release),
		hermes.Consumer(hermes.MacOS, hermes.Release),
		hermes.Consumer(hermes.Linux, hermes.Development),
		hermes.Consumer(hermes.MacOS, hermes.Development),
		hermes.Intl(hermes.Linux),
		hermes.Intl(hermes.MacOS),
		swiftjava.Generator("android.generator"),
		androidjni.Runtime("android.swift-java", "android.generator"),
		androidjni.Bindings(graph.Module(androidjni.Module).Path, "android.bindings", "android.generator", "android.swift-java"),
		android.SDK(graph, "android.sdk", androidPrebuilt.Name, "android.bindings"),
		android.AAR(),
		android.Candidate(),
		android.Distribution(),
		android.Host(graph, "android.host", androidPrebuilt.Name, "android.bindings"),
		android.Project("android.project", "android.host"),
		androidsmoke.Emulator(),
		androidsmoke.EmulatorValidation(),
		androidsmoke.Device(),
		androidsmoke.Validation(),
		cef.Distribution("cef.linux-x86_64", role.Linux),
		cef.Distribution("cef.macos-arm64", role.MacOS),
		vulkan.Generate("vulkan.generate"),
		wayland.Baseline("wayland.libwayland-baseline"),
		wayland.SurfaceRelease("wayland.libwayland-1.25"),
		wayland.Current("wayland.libwayland-current"),
		wayland.Syntax(),
		wayland.Generate("wayland.generate"),
		wayland.GeneratorTests("test.wayland-generator.linux-x86_64"),
		winfixture.Task(),
		cxxinterop.Generate("swift-cxx-interop.generate"),
		windowsapi.Generate("windows.generate"),
		spirv.Generate("gpu-view-shaders.generate", spirv.GPUView),
		spirv.Generate("composition-shaders.generate", spirv.Composition),
		spirv.Generate("browser-composition-shaders.generate", spirv.BrowserComposition),
	}
	for _, generator := range Generators {
		tasks = append(tasks, generator.Check())
	}
	lanes := lanesFrom(graph, test, sdkBuild, linuxPrebuilt.Name, macOSPrebuilt.Name)
	// The builds the lanes run, then the default development runtime, so a
	// change that breaks it fails before anyone runs it (collider run adds
	// the other selections), then the lanes, one of which runs the runtime.
	laneTasks := testlane.Tasks(graph, lanes)
	isLane := func(t task.Task) bool {
		return slices.ContainsFunc(lanes, func(lane testlane.Lane) bool { return lane.Name == t.Name })
	}
	tasks = Merge(tasks, slices.DeleteFunc(slices.Clone(laneTasks), isLane))
	// Upstream's tests bundle from the fork's tree, which the builds read.
	tasks = append(tasks, nitro.Bundle(nitro.Linux), nitro.Bundle(nitro.MacOS))
	runtime, err := devruntime.Tasks(graph, devruntime.Selection{Debug: test.Name == framework.Debug.Name}, linuxPrebuilt.Name)
	if err != nil {
		panic(err)
	}
	tasks = Merge(tasks, runtime)
	tasks = append(tasks, slices.DeleteFunc(laneTasks, func(t task.Task) bool { return !isLane(t) })...)
	tasks = append(tasks, tracy.Task())
	native := framework.Build{Configuration: test, Role: role.Linux}
	compiled := map[string]bool{}
	for _, fixture := range []struct{ id, module string }{
		{"input", "BitmeadowInput"},
		{"geometry", "BitmeadowGeometry"},
		{"time", "TimeConversion"},
		{"paint", "BitmeadowGraphics"},
		{"frame", "RenderModel"},
		{"app", "BitmeadowApp"},
		{"foundation", "FoundationClient"},
		{"synchronization", "BitmeadowSynchronization"},
		{"diagnostics", "BitmeadowDiagnostics"},
		{"resources", "ResourceOwnership"},
	} {
		// Native and portable closures differ when an adapter such as
		// Tracy is available only on native targets.
		roots := []string{fixture.module}
		switch fixture.id {
		case "app":
			roots = append(roots, "BitmeadowUI", "BitmeadowSynchronization")
		case "frame":
			roots = append(roots, "BitmeadowRendering", "BitmeadowTextMetrics")
		}
		closure := graph.Closure(roots, "")
		var products []check.Product
		for _, name := range graph.Closure(roots, framework.Linux) {
			slot := "module"
			if graph.Module(name).Kind == framework.CLibrary {
				slot = "interface"
			}
			products = append(products, check.Product{
				Name: name, Module: native.CompileTask(name), Library: native.LinkTask(name),
				ImportSlot: slot,
			})
		}
		for _, name := range closure {
			m := graph.Module(name)
			if compiled[name] {
				continue
			}
			// Ownership is policy: neither field changes how a module compiles.
			// Wasm compiles without package optimization, so HiddenStorage
			// excludes nothing.
			plain := framework.Module{Name: name, Domain: m.Domain, Targets: m.Targets, Path: m.Path,
				Kind: framework.Library, Public: m.Public, Client: m.Client, HiddenStorage: m.HiddenStorage}
			if wasm.CLibrary(name) {
				plain.Kind = framework.CLibrary
			}
			for _, dep := range m.Imports {
				plain.Imports = append(plain.Imports, framework.Import{Name: dep.Name, Platforms: dep.Platforms})
			}
			if !reflect.DeepEqual(m, plain) {
				panic("update the portable Wasm build for the new " + name + " declaration")
			}
			deps := graph.Closure([]string{name}, "")
			pkg := "Bitmeadow"
			if m.Client {
				pkg = ""
			}
			tasks = append(tasks, wasm.Library(name, m.Path, pkg, deps[:len(deps)-1]))
			compiled[name] = true
		}
		source := "integration-tests/wasm-" + fixture.id + "/main.swift"
		packageName := comparisonPackage(graph.Module(fixture.module))
		if fixture.id == "app" {
			tasks = append(tasks, bindings.Task())
			// The host installs package-scoped services, just like native assembly.
			packageName = "Bitmeadow"
		}
		binary := wasm.Command(fixture.id, source, packageName, closure)
		comparison := check.Comparison{
			Name: "test.wasm-" + fixture.id + "." + role.Linux, Source: source,
			Binary: binary.Name, Native: products, Target: binary.Target, Configuration: test.Name, Package: packageName,
		}
		tasks = append(tasks, binary, comparison.Task())
	}
	if test.Name == framework.Release.Name {
		apple := framework.Build{Graph: graph, Role: role.MacOS, Configuration: sdkBuild, Skia: macOSPrebuilt.Name}
		linux := framework.Build{Graph: graph, Role: role.Linux, Configuration: sdkBuild, Skia: linuxPrebuilt.Name}
		tasks = Merge(tasks, apple.Tasks(sdk.Products(graph, framework.MacOS)))
		tasks = Merge(tasks, linux.Tasks(sdk.Products(graph, framework.Linux)))
		tasks = append(tasks,
			applesdk.Slice(apple, macOSSlice.Task, macOSPrebuilt.Name),
			linuxsdk.Slice(linux, linuxSlice.Task, linuxPrebuilt.Name))
		windows := framework.Build{Graph: graph, Role: role.Windows, Configuration: sdkBuild, Skia: windowsPrebuilt.Name}
		tasks = Merge(tasks, windows.Tasks(sdk.Products(graph, framework.Windows)))
		tasks = append(tasks, windowssdk.Slice(windows, windowsSlice.Task, windowsPrebuilt.Name))
		windowsReport := surface.Report(windows)
		macOSReport := surface.Report(apple)
		linuxReport := surface.Report(linux)
		windowsSymbols, macOSSymbols, linuxSymbols := surface.Symbols(windows), surface.Symbols(apple), surface.Symbols(linux)
		tasks = append(tasks, macOSSymbols, linuxSymbols, windowsSymbols,
			macOSReport, release.Check(macOSSlice, macOSReport),
			linuxReport, release.Check(linuxSlice, linuxReport),
			windowsReport, release.Check(windowsSlice, windowsReport),
			release.Package(packageOf(LinuxTarget), linuxSlice, linuxReport.Name, linuxSymbols.Name),
			release.Package(packageOf(MacOSTarget), macOSSlice, macOSReport.Name, macOSSymbols.Name),
			release.Package(packageOf(WindowsTarget), windowsSlice, windowsReport.Name, windowsSymbols.Name),
			androidrelease.Package(packageOf(AndroidTarget)))
		web := webframework.Resolve(modules.Declared())
		tasks = append(tasks, webcompiler.Task(), websdk.Task(), webport.Task(), webruntime.Task(),
			webkitbindings.Task(), webskia.Task(),
			web.Task(webframework.Frameworks), web.Task(webframework.Host),
			webrender.Task(web), webapp.Task(web), webapp.Package(packageOf(WebTarget)))
		tasks = append(tasks, webcheck.Tasks()...)
	}
	for index := range tasks {
		if group, ok := groups[tasks[index].Name]; ok {
			tasks[index].Group = group
		}
		tasks[index].Scope = scope(tasks[index])
	}
	return tasks
}

// Only internal comparisons get first-party package access.
func comparisonPackage(m framework.Module) string {
	if m.Public || m.Client {
		return ""
	}
	return "Bitmeadow"
}

// Group the standalone toolchains and the Wayland fixtures. Runtime
// assembly follows its framework configuration, including in debug.
var groups = map[string]string{
	"skia.prebuilt.android-arm64": "android", "android.generator": "android", "android.swift-java": "android", "android.bindings": "android", "android.host": "android", "android.sdk": "android", "android.candidate": "android", "android.distribution": "android", "android.aar": "android", "android.project": "android",
	"test.wayland-generator.linux-x86_64": "tests", "wayland.libwayland-baseline": "tests",
	"wayland.libwayland-1.25":      "tests",
	"tracy.receivers.linux-x86_64": "tracy",
	"hermes.release.linux-x86_64":  "hermes", "test.hermes-consumer.linux-x86_64": "hermes",
	"test.hermes-intl.linux-x86_64":   "hermes",
	"hermes.development.linux-x86_64": "hermes", "test.hermes-consumer-development.linux-x86_64": "hermes",
}

// sanitized are the workloads each sanitizer runs on Linux: a suite of a
// test product, or harness executables.
var sanitized = []struct {
	sanitizer, name, product, suite string
	executables                     []string
}{
	{sanitizer: "address", name: "wayland-wire", product: "WaylandWireTests", suite: "WaylandWireTests"},
	{sanitizer: "address", name: "wayland-resource-failure", product: "WaylandServerTests", suite: "WaylandResourceOwnershipTests"},
	{sanitizer: "address", name: "core-runtime-graph", product: "RuntimeGraphTests", suite: "RuntimeGraphTests"},
	{sanitizer: "address", name: "core-publication-lifetime", product: "UITests", suite: "BitmeadowFoundationPublicationStressTests"},
	{sanitizer: "address", name: "core-view-links", product: "UITests", suite: "ViewLinkTests"},
	{sanitizer: "address", name: "core-layout-lifetime", product: "UITests", suite: "RetainedLayoutTests"},
	{sanitizer: "address", name: "linux-dbus", product: "LinuxDBusTests", suite: "DBusConnectionTests"},
	{sanitizer: "address", name: "linux-accessibility-wire", product: "LinuxAccessibilityTests", suite: "AtSPIWireBoundaryTests"},
	{sanitizer: "address", name: "compositor-wayland-lifetime", product: "CompositorWaylandRuntimeTests", suite: "WaylandProtocolConformanceTests"},
	{sanitizer: "address", name: "compositor-wayland-release", product: "CompositorWaylandRuntimeTests", suite: "WaylandRuntimeReleaseTests"},
	{sanitizer: "address", name: "compositor-frame-copies", product: "CompositorWaylandRuntimeTests", suite: "FrameCopySchedulerTests"},
	{sanitizer: "address", name: "compositor-lock-gate", product: "CompositorWaylandRuntimeTests", suite: "SessionLockGateTests"},
	{sanitizer: "address", name: "compositor-frame-requests", product: "RenderServerRuntimeTests", suite: "FrameRequestTests"},
	{sanitizer: "address", name: "compositor-output-changes", product: "RenderServerRuntimeTests", suite: "OutputStateOwnershipTests"},
	{sanitizer: "address", name: "compositor-seat-open-failure", product: "CompositorInputTests", suite: "SeatSessionOwnershipTests"},
	{sanitizer: "address", name: "compositor-drm-lifecycle", product: "CompositorRendererLinuxTests", suite: "DrmOutputTests"},
	{sanitizer: "address", name: "shell-transfer-lifetime", product: "WindowClientPasteboardIntegrationTests", suite: "BitmeadowPlatformTransportStressTests"},
	{sanitizer: "address", name: "vulkan-borrows", product: "VulkanTests", suite: "VulkanBorrowTests"},
	{sanitizer: "undefined", name: "vulkan-borrows", product: "VulkanTests", suite: "VulkanBorrowTests"},
	{sanitizer: "undefined", name: "core-boundaries", product: "RendererVulkanTests", suite: "BitmeadowVulkanDmaBufTests"},
	{sanitizer: "undefined", name: "core-pixel-boundaries", product: "RenderModelTests", suite: "RawPixelBufferTests"},
	{sanitizer: "undefined", name: "linux-accessibility-numeric-boundaries", product: "LinuxAccessibilityTests", suite: "AtSPIWireBoundaryTests"},
	{sanitizer: "undefined", name: "compositor-layout-boundaries", product: "CompositorWaylandRuntimeTests", suite: "DmabufLayoutValidatorTests"},
	{sanitizer: "undefined", name: "compositor-wayland-release", product: "CompositorWaylandRuntimeTests", suite: "WaylandRuntimeReleaseTests"},
	{sanitizer: "undefined", name: "shell-wire-boundaries", product: "WindowClientInputIntegrationTests", suite: "BitmeadowDesktopTextInputWireTests"},
	{sanitizer: "thread", name: "vulkan-ownership", product: "VulkanTests", suite: "VulkanOwnershipTests"},
	{sanitizer: "thread", name: "compositor-owner-thread", product: "CompositorRendererLinuxTests", suite: "OwnerThreadTests"},
	{sanitizer: "thread", name: "wayland-client", product: "WaylandClientTests", suite: "WaylandClientTests"},
	{sanitizer: "thread", name: "wayland-resource-ownership", product: "WaylandServerTests", suite: "WaylandResourceOwnershipTests"},
	{sanitizer: "thread", name: "harnesses", executables: []string{
		"CoreThreadSanitizerHarness", "LinuxThreadSanitizerHarness",
		"RenderServerThreadSanitizerHarness", "ShellThreadSanitizerHarness",
	}},
}

// appleGPUTests need an Apple GPU family, which hosted runners lack.
var appleGPUTests = []string{"CompositionMetalTests", "GPUMetalTests", "RendererMetalTests", "GPUViewportTests", "MacPresentationTests"}

// metalTests render through whatever GPU the Mac has, a hosted runner's
// software one included, so they run on the host beside its drivers.
var metalTests = []string{"SkiaGraphiteTests"}

// displayTests launch applications that fill the Mac's own display, where
// its GPU works for a display it drives. They run in the mac-display lane.
var displayTests = []string{"MacHostIntegrationTests"}

// sessionTests run the shipped session: on the test seat in the session-kms
// lane, on the machine's own seat in the session-seat lane. Each test
// declares the tiers it runs on, so both lanes run the whole suite. Only the
// machine's own seat measures: there the GPU works for a display it drives.
var sessionTests = []string{"SessionIntegrationTests"}

// sessionPackages are what a session starts and reads on the host itself:
// the bus daemon behind its session bus and its accessibility bus, and
// AT-SPI's configuration of that bus with the registry it activates. A
// suite that starts sessions runs on the host, where the user's service
// manager starts their applications, so its lane names them.
var sessionPackages = []string{"at-spi2-core", "dbus-daemon"}

// EditorBuild is the build an editor on a host of the role works against:
// the role's release frameworks, which CI publishes.
func EditorBuild(name string) (framework.Build, error) {
	build := framework.Build{Graph: Graph(), Configuration: framework.Release, Role: name}
	switch name {
	case role.MacOS:
		build.Skia, build.Hermes = skia.Prebuilt(skia.MacOS).Name, hermes.Tree(hermes.MacOS, hermes.Release)
	case role.Linux:
		build.Skia, build.Hermes = skia.Prebuilt(skia.Linux).Name, hermes.Tree(hermes.Linux, hermes.Release)
	default:
		return framework.Build{}, fmt.Errorf("no editor build for role %s", name)
	}
	return build, nil
}

// Lanes are every test, benchmark, and sanitizer run on both roles, with
// the tests built in test: Release, or Debug for a developer debugging.
func Lanes(graph framework.Graph, test framework.Configuration, linuxSkia, macOSSkia string) []testlane.Lane {
	return lanesFrom(graph, test, sdkConfiguration, linuxSkia, macOSSkia)
}

func lanesFrom(graph framework.Graph, test, sdkBuild framework.Configuration, linuxSkia, macOSSkia string) []testlane.Lane {
	// Tests run the release Hermes, which the development flavor's debugger
	// is no part of.
	macOS := framework.Build{
		Graph: graph, Configuration: test, Role: role.MacOS, Skia: macOSSkia, Hermes: hermes.Tree(hermes.MacOS, hermes.Release),
	}
	linux := func(configuration framework.Configuration) framework.Build {
		return framework.Build{
			Graph: graph, Configuration: configuration, Role: role.Linux, Skia: linuxSkia, Hermes: hermes.Tree(hermes.Linux, hermes.Release),
		}
	}
	var lanes []testlane.Lane
	for _, suite := range suites(graph, framework.MacOS) {
		if slices.Contains(displayTests, suite) {
			continue
		}
		lane := testlane.Lane{
			Name: "test." + suite + "." + role.MacOS, Build: macOS, Suites: []string{suite},
			Metal: slices.Contains(metalTests, suite), Fixture: fixture(suite, nitro.MacOS),
		}
		if slices.Contains(appleGPUTests, suite) {
			lane.Name = "test.apple-gpu." + suite + "." + role.MacOS
			lane.Hardware = "an Apple GPU family"
			lane.MetalValidation = true
		}
		if suite == "GPUMetalTests" {
			// Validation allocates, so what encoding allocates is counted
			// without it.
			allocations := lane
			allocations.Name = "test.apple-gpu.allocations." + role.MacOS
			allocations.MetalValidation = false
			allocations.Selection = task.TestSelection{Filters: []string{"AllocationTests"}}
			lanes = append(lanes, allocations)
			lane.Selection = task.TestSelection{Skips: []string{"AllocationTests"}}
		}
		lanes = append(lanes, lane)
	}
	// Its frames are judged as an application built with the SDK draws them.
	shipped := macOS
	if test.Name == framework.Release.Name {
		shipped.Configuration = sdkBuild
	}
	lanes = append(lanes, testlane.Lane{
		Name: "test.mac-display." + role.MacOS, Build: shipped, Suites: displayTests, OwnDisplay: true,
		Hardware: "this Mac's own GPU and display",
	})
	// The suites built for Windows run on the role's own runner. Swift
	// Testing on Windows is a DLL over the Swift runtime's, so a runner links
	// its frameworks statically and loads the runtime's DLLs.
	windowsTests := test
	windowsTests.Static = true
	windows := framework.Build{Graph: graph, Configuration: windowsTests, Role: role.Windows}
	for _, suite := range suites(graph, framework.Windows) {
		// It draws through Skia, which this build lacks. A Linux host runs it.
		if suite == "WindowsGPUViewTests" {
			continue
		}
		lanes = append(lanes, testlane.Lane{
			Name: "test." + suite + "." + role.Windows, Build: windows, Suites: []string{suite},
		})
	}
	for _, suite := range suites(graph, framework.Linux) {
		if slices.Contains(sessionTests, suite) {
			continue
		}
		skips := []string{"gpu(DRM|Loader|Headless)_"}
		if suite == "WaylandLoopbackTests" {
			skips = append(skips, "(baseline|surfaceRelease|current)LibraryNegotiation")
		}
		lane := testlane.Lane{
			Name: "test." + suite + "." + role.Linux, Build: linux(test), Suites: []string{suite},
			Selection: task.TestSelection{Skips: skips}, Fixture: fixture(suite, nitro.Linux),
		}
		if graph.Module(suite).StartsSessions {
			lane.Tools = sessionPackages
		}
		lanes = append(lanes, lane)
	}
	lanes = append(lanes,
		// The Vulkan loader, linked and dispatching without a device.
		testlane.Lane{
			Name: "test.gpu-loader." + role.Linux, Build: linux(test), Suites: []string{"CompositorRendererLinuxTests"},
			Selection: task.TestSelection{Filters: []string{"gpuLoader_"}},
		},
		// Offscreen rendering on a GPU's DRM render node, which hosted
		// runners lack: it runs on hardware. Bitmeadow never renders on a
		// software driver, so no lane draws on one.
		testlane.Lane{
			Name: "test.gpu-headless." + role.Linux, Build: linux(test), Suites: []string{"CompositorRendererLinuxTests"},
			Selection: task.TestSelection{Filters: []string{"gpuHeadless_"}}, RenderNode: true,
			Hardware: "a GPU's DRM render node",
			Tools:    []string{"vulkan-validationlayers"},
		},
		// GBM allocation and dma-buf import on a GPU's DRM render node, which
		// hosted runners lack: it runs on hardware. A virtual display on the
		// test seat takes the GPU's frames over PRIME. Two renderers on the
		// one GPU, each driving a display, stand in for two GPUs.
		testlane.Lane{
			Name: "test.gpu-drm." + role.Linux, Build: linux(test),
			Suites:    []string{"CompositorRendererLinuxTests", "CompositorRenderRuntimeTests", "GPUVulkanTests", "LinuxHostIntegrationTests"},
			Selection: task.TestSelection{Filters: []string{"gpuDRM_"}}, RenderNode: true, VirtualDisplay: 2,
			Hardware: "a GPU's DRM render node and the test seat's virtual displays",
			// kitty is the real client window motion runs against, and
			// dbus-daemon the bus an idle application waits on.
			Tools: []string{"mesa-vulkan-drivers", "vulkan-validationlayers", "kitty", "dbus-daemon"},
		},
		// The session as it ships: nucomp session on the test seat's vkms
		// displays, rendering on the GPU, driven through uinput devices and
		// observed through its control socket.
		testlane.Lane{
			Name: "test.session-kms." + role.Linux, Build: linux(test),
			Suites: sessionTests, RenderNode: true,
			Runtime:  devruntime.Selection{Debug: test.Name == framework.Debug.Name}.Name(),
			Shell:    devruntime.Selection{Debug: test.Name == framework.Debug.Name}.ShellName(),
			Hardware: "a GPU's DRM render node and the test seat's virtual displays",
			Tools:    slices.Concat(sessionPackages, []string{"mesa-vulkan-drivers", "kitty", "xwayland"}),
		},
		// The same session on this machine's own GPU, connectors, and seat0,
		// from a VT with a logind session: the suites that make sense on real
		// hardware, and the checks vkms cannot model. It takes over the
		// display, so it runs only when named and confirmed.
		testlane.Lane{
			Name: "test.session-seat." + role.Linux, Build: linux(test),
			Suites: sessionTests, RenderNode: true, OwnSeat: true,
			Runtime:  devruntime.Selection{Debug: test.Name == framework.Debug.Name}.Name(),
			Shell:    devruntime.Selection{Debug: test.Name == framework.Debug.Name}.ShellName(),
			Hardware: "this machine's own GPU, connectors, and seat",
			Tools:    slices.Concat(sessionPackages, []string{"kitty", "xwayland"}),
		},
		// Only the client loopback and independent C oracle load libwayland.
		// Each pin runs the same binaries with its own negotiation assertion.
		testlane.Lane{
			Name: "test.libwayland-baseline." + role.Linux, Build: linux(test),
			Suites:    []string{"WaylandLoopbackTests", "WaylandWireTests"},
			Selection: task.TestSelection{Skips: []string{"(current|surfaceRelease)LibraryNegotiation"}},
			Libraries: "wayland.libwayland-baseline",
		},
		testlane.Lane{
			Name: "test.libwayland-1.25." + role.Linux, Build: linux(test),
			Suites:    []string{"WaylandLoopbackTests"},
			Selection: task.TestSelection{Filters: []string{"surfaceReleaseLibraryNegotiation"}},
			Libraries: "wayland.libwayland-1.25",
		},
		testlane.Lane{
			Name: "test.libwayland-current." + role.Linux, Build: linux(test),
			Suites:    []string{"WaylandLoopbackTests", "WaylandWireTests"},
			Selection: task.TestSelection{Skips: []string{"(baseline|surfaceRelease)LibraryNegotiation"}},
			Libraries: "wayland.libwayland-current",
		},
	)
	// Benchmarks: each run is recorded against the products it measured.
	// A measurement runs on the host itself, beside the host's own
	// libraries, and needs the machine to itself: a hosted runner shares
	// its processor, and two of its runs of one program differ by more than
	// the changes a measurement is taken to judge. No hosted job runs one.
	// The Wayland benchmarks link the compositor's input and X11 bindings,
	// whose libraries no base system holds, so the lane names their
	// packages and a host installs them with its role.
	for _, benchmark := range []struct {
		name, executable string
		tools            []string
	}{
		{name: "core", executable: "HeadlessBenchmarks"},
		{name: "linux", executable: "LinuxBenchmarks"},
		{name: "wayland", executable: "WaylandBenchmarks", tools: []string{
			"libinput10", "libseat1", "libxcb-composite0", "libxcb-ewmh2", "libxcb-icccm4", "libxcb-res0", "libxcb-xfixes0", "libxkbcommon0",
		}},
	} {
		lanes = append(lanes, testlane.Lane{
			Name: "benchmark." + benchmark.name + "." + role.Linux, Build: linux(framework.Release),
			Executables: []string{benchmark.executable}, Measure: true, Tools: benchmark.tools,
			Hardware: "a machine that runs nothing else while it measures",
		})
	}
	// Keep phase clocks out of the release comparison. The two programs
	// exercise the same arranged-view workload and structural budgets.
	phases := framework.Release
	phases.Name = "publication-phases"
	phases.Swift = append(slices.Clone(phases.Swift), "-D", "PUBLICATION_PHASES")
	phases.C = append(slices.Clone(phases.C), "-DPUBLICATION_PHASES")
	lanes = append(lanes, testlane.Lane{
		Name: "benchmark.publication-phases." + role.Linux, Build: linux(phases),
		Executables: []string{"HeadlessBenchmarks"}, Measure: true,
		Hardware: "a machine that runs nothing else while it measures",
	})
	lanes = append(lanes, testlane.Lane{
		Name: "benchmark.shm." + role.Linux, Build: linux(framework.Release),
		Executables: []string{"WaylandShmProbe"}, Measure: true,
		Hardware: "two physical CPU cores for isolated SHM placement trials",
	})
	configurations := map[string]framework.Configuration{
		"address": framework.Address, "undefined": framework.Undefined, "thread": framework.Thread,
	}
	for _, workload := range sanitized {
		lane := testlane.Lane{
			Name:  "sanitize." + workload.sanitizer + "." + workload.name + "." + role.Linux,
			Build: linux(configurations[workload.sanitizer]), Executables: workload.executables,
		}
		if workload.product != "" {
			lane.Suites = []string{workload.product}
			lane.Selection = task.TestSelection{Filters: []string{workload.suite}}
		}
		lanes = append(lanes, lane)
	}
	return lanes
}

// fixture is the producer whose tree a suite's runs read on a role: for the
// suite that runs upstream Nitro's tests, their bundle.
func fixture(suite string, platform nitro.Platform) string {
	if suite == "NitroUpstreamTests" {
		return nitro.Tests(platform)
	}
	return ""
}

// suites are the test suites platform builds, in declaration order.
func suites(graph framework.Graph, platform framework.Platform) []string {
	present := graph.Present(platform)
	var names []string
	for _, module := range graph.Modules {
		if module.Kind == framework.TestSuite && present[module.Name] {
			names = append(names, module.Name)
		}
	}
	return names
}

// Merge appends the tasks of more that tasks does not already declare.
func Merge(tasks, more []task.Task) []task.Task {
	for _, candidate := range more {
		if !slices.ContainsFunc(tasks, func(t task.Task) bool { return t.Name == candidate.Name }) {
			tasks = append(tasks, candidate)
		}
	}
	return tasks
}
