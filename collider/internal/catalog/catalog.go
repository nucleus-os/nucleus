// Package catalog assembles every task Collider can resolve, producers before
// their consumers.
package catalog

import (
	"fmt"
	"reflect"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/android"
	"github.com/nucleus-os/nucleus/collider/internal/androidjni"
	"github.com/nucleus-os/nucleus/collider/internal/androidrelease"
	"github.com/nucleus-os/nucleus/collider/internal/androidsmoke"
	"github.com/nucleus-os/nucleus/collider/internal/androidstandalone"
	"github.com/nucleus-os/nucleus/collider/internal/applecontract"
	"github.com/nucleus-os/nucleus/collider/internal/applemodule"
	"github.com/nucleus-os/nucleus/collider/internal/applesdk"
	"github.com/nucleus-os/nucleus/collider/internal/cef"
	"github.com/nucleus-os/nucleus/collider/internal/cxxinterop"
	"github.com/nucleus-os/nucleus/collider/internal/devruntime"
	"github.com/nucleus-os/nucleus/collider/internal/docc"
	"github.com/nucleus-os/nucleus/collider/internal/dxil"
	"github.com/nucleus-os/nucleus/collider/internal/fixture"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/generated"
	"github.com/nucleus-os/nucleus/collider/internal/layoutbench"
	"github.com/nucleus-os/nucleus/collider/internal/layoutreport"
	"github.com/nucleus-os/nucleus/collider/internal/linuxsdk"
	"github.com/nucleus-os/nucleus/collider/internal/modules"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
	"github.com/nucleus-os/nucleus/collider/internal/skiasdk"
	"github.com/nucleus-os/nucleus/collider/internal/slang"
	"github.com/nucleus-os/nucleus/collider/internal/spirv"
	"github.com/nucleus-os/nucleus/collider/internal/surface"
	"github.com/nucleus-os/nucleus/collider/internal/swiftjava"
	"github.com/nucleus-os/nucleus/collider/internal/swifttesting"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/testlane"
	"github.com/nucleus-os/nucleus/collider/internal/tracy"
	"github.com/nucleus-os/nucleus/collider/internal/vulkan"
	"github.com/nucleus-os/nucleus/collider/internal/wasm"
	"github.com/nucleus-os/nucleus/collider/internal/wasm/bindings"
	"github.com/nucleus-os/nucleus/collider/internal/wasm/check"
	"github.com/nucleus-os/nucleus/collider/internal/wayland"
	"github.com/nucleus-os/nucleus/collider/internal/webapp"
	"github.com/nucleus-os/nucleus/collider/internal/webcompiler"
	"github.com/nucleus-os/nucleus/collider/internal/webframework"
	"github.com/nucleus-os/nucleus/collider/internal/webgpuview"
	"github.com/nucleus-os/nucleus/collider/internal/webkitbindings"
	"github.com/nucleus-os/nucleus/collider/internal/webport"
	"github.com/nucleus-os/nucleus/collider/internal/webrender"
	"github.com/nucleus-os/nucleus/collider/internal/webruntime"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
	"github.com/nucleus-os/nucleus/collider/internal/webskia"
	"github.com/nucleus-os/nucleus/collider/internal/webthreads"
	"github.com/nucleus-os/nucleus/collider/internal/windispatch"
	"github.com/nucleus-os/nucleus/collider/internal/windowsapi"
	"github.com/nucleus-os/nucleus/collider/internal/windowssdk"
	"github.com/nucleus-os/nucleus/collider/internal/winfixture"
	"github.com/nucleus-os/nucleus/collider/internal/winproton"
)

// Generators are the generators whose trees the checkout commits.
var Generators = []generated.Generator{
	{Name: "vulkan", Producer: "vulkan.generate", Roots: []string{vulkan.Bindings}},
	{Name: "wayland", Producer: "wayland.generate", Roots: wayland.Roots},
	{Name: "swift-cxx-interop", Producer: "swift-cxx-interop.generate", Roots: []string{cxxinterop.Root}},
	{Name: "windows", Producer: "windows.generate", Roots: windowsapi.Outputs()},
	{Name: "d3d12-shaders", Producer: "d3d12-shaders.generate", Role: role.Linux, Roots: []string{dxil.Scenes.Output}},
	{Name: "gpu-view-shaders", Producer: "gpu-view-shaders.generate", Role: role.Linux, Roots: []string{spirv.GPUView.Output}},
	{Name: "gpu-view-d3d12-shaders", Producer: "gpu-view-d3d12-shaders.generate", Role: role.Linux, Roots: []string{dxil.GPUView.Output}},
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
	local := append(windispatch.Tasks(), swifttesting.Task())
	// The cross-build makes Windows programs; Windows test suites build on
	// the role's own runner, where Swift Testing is.
	local = Merge(local, Windows(graph).Tasks(slices.DeleteFunc(graph.Roots(framework.Windows), func(root string) bool {
		return graph.Module(root).Kind == framework.TestSuite
	})))
	windowsSDK := Windows(graph)
	windowsSDK.Configuration = sdkConfiguration
	local = Merge(local, windowsSDK.Tasks(sdk.Products(graph, framework.Windows)))
	slice := windowssdk.Slice(windowsSDK, "sdk.slice.windows.linux-x86_64", windowsSDK.Skia)
	consumer := windowssdk.CrossConsumer("sdk.consumer.windows.linux-x86_64", slice.Name)
	local = append(local, surface.Report(windowsSDK), slice, consumer, testlane.ProtonLane{
		Name: "test.windows-sdk.proton." + role.Linux, Build: windowsSDK, Consumer: consumer.Name,
		Executable: "WindowsConsumer", Seconds: 120, Direct3D12: true,
		Runs: []testlane.ProtonRun{
			{Name: "layout", WithoutD3D12: true, Args: []string{"--layout-check"}},
			{Name: "automatic"},
			{Name: "vulkan", WithoutD3D12: true, Args: []string{"vulkan"}},
			{Name: "direct3d12", Args: []string{"direct3d12"}},
		},
	}.Task())
	// The Windows host on the tests' GPU under Proton. The fixture checks
	// itself and exits 0 only once its check passed and the application
	// shut down: a click through the system's input queue reaches its
	// button, and its window resizes live, minimizes and restores, at a
	// scale of 1 and of 1.5, and its scenes show the user's light or dark
	// choice and accent, and follow a change of them, and text copied in
	// either direction arrives as the other side writes it.
	hostRuns := []testlane.ProtonRun{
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
	}
	local = append(local, testlane.ProtonLane{
		Name: "test.windows-host.proton." + role.Linux, Build: Windows(graph),
		Executable: "WindowsHostFixtureApp", Seconds: 120, Runs: hostRuns,
	}.Task())
	// The same application and checks, drawn and presented through Direct3D
	// 12: Graphite on Dawn's device, with a DXGI swap chain.
	var direct3D12Runs []testlane.ProtonRun
	for _, run := range hostRuns {
		run.Args = append(slices.Clone(run.Args), "--direct3d12")
		direct3D12Runs = append(direct3D12Runs, run)
	}
	// A view the application draws with Direct3D 12, in a window on either
	// path. The Vulkan path's own lane has no Direct3D 12 to draw it with.
	direct3D12Runs = append(direct3D12Runs,
		testlane.ProtonRun{Name: "gpu-view", Args: []string{"--gpu-view-check", "--direct3d12"}},
		testlane.ProtonRun{Name: "gpu-view-vulkan", Args: []string{"--gpu-view-check"}})
	local = append(local, testlane.ProtonLane{
		Name: "test.windows-launch.proton." + role.Linux, Build: Windows(graph),
		Executable: "WindowsHostFixtureApp", Seconds: 120, Direct3D12: true,
		Runs: []testlane.ProtonRun{
			{Name: "missing", WithoutD3D12: true, Args: []string{"--missing-check", "--press-check"}},
			{Name: "required", WithoutD3D12: true, Args: []string{"--required-check"}},
			{Name: "preferred", Args: []string{"--prefer-direct3d12", "--press-check"}},
			{Name: "fallback", Args: []string{"--fallback-check", "--press-check"}},
		},
	}.Task())
	local = append(local, testlane.ProtonLane{
		Name: "test.windows-host-d3d12.proton." + role.Linux, Build: Windows(graph),
		Executable: "WindowsHostFixtureApp", Seconds: 120, Direct3D12: true, Runs: direct3D12Runs,
	}.Task())
	// GPUD3D12 on the tests' GPU under Proton's VKD3D-Proton: the triangle
	// scene's pixels match its geometry with its front face in front and
	// then behind, invalid shaders and configurations fail with errors,
	// resources dropped under load are released once the GPU is done, and
	// the scene presents to a window through a DXGI swap chain as it
	// resizes, hides, paces and is replaced. Device removal goes
	// unchecked: VKD3D-Proton's RemoveDevice is a stub that leaves the
	// device running.
	local = append(local, testlane.ProtonLane{
		Name: "test.d3d12.proton." + role.Linux, Build: Windows(graph),
		Executable: "D3D12FixtureApp", Seconds: 60, Direct3D12: true,
		Runs: []testlane.ProtonRun{
			{Name: "triangle"},
			{Name: "invalid-shaders", Args: []string{"--invalid-shaders"}},
			{Name: "failed-initialization", Args: []string{"--failed-initialization"}},
			{Name: "cleanup-under-load", Args: []string{"--cleanup-under-load"}},
			{Name: "present", Args: []string{"--present"}},
			{Name: "resize", Args: []string{"--resize"}},
			{Name: "hidden", Args: []string{"--hidden"}},
			{Name: "pacing", Args: []string{"--pacing"}},
			{Name: "teardown", Args: []string{"--teardown"}},
		},
	}.Task())
	// Graphite through Dawn on the tests' GPU under VKD3D-Proton: shapes,
	// a path and text match Skia's CPU rasterizer drawing the same scene,
	// an uploaded image draws its pixels, submissions complete in order
	// with no error from Dawn's validation, and a lost device fails what
	// is drawn on it next.
	local = append(local, testlane.ProtonLane{
		Name: "test.dawn.proton." + role.Linux, Build: Windows(graph),
		Executable: "DawnGraphiteFixtureApp", Seconds: 60, Direct3D12: true,
		Runs: []testlane.ProtonRun{{Name: "scenes"}, {Name: "loss", Args: []string{"--loss"}},
			{Name: "pipelines", Args: []string{"--pipelines"}}, {Name: "memory", Args: []string{"--memory"}},
			{Name: "shared-frames", Args: []string{"--shared-frames"}}, {Name: "shared-fences", Args: []string{"--shared-fences"}},
			{Name: "shared-refusals", Args: []string{"--shared-refusals"}}, {Name: "shared-cancel", Args: []string{"--shared-cancel"}},
			{Name: "shared-loss", Args: []string{"--shared-loss"}}},
	}.Task())
	// GPUView on the tests' GPU: an application draws on Direct3D 12 and the
	// window's renderer composes the images.
	windowsTests := Windows(graph)
	windowsTests.Configuration = framework.WindowsTests()
	local = Merge(local, windowsTests.Tasks([]string{"WindowsGPUViewTests"}))
	local = append(local, testlane.ProtonLane{
		Name: "test.gpu-view.proton." + role.Linux, Build: windowsTests,
		Executable: "WindowsGPUViewTests", Suite: true, Seconds: 120, Direct3D12: true,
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
		local = append(local, websdk.Task(websdk.Threaded), webthreads.Probe(webthreads.Control, web),
			webthreads.Probe(webthreads.Swift, web), webthreads.Probe(webthreads.Snapshot, web))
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

	bridges := skiasdk.Bridges{
		Drawing: graph.Module("SkiaGraphiteBridge").Path,
		Text:    graph.Module("TextBackendNative").Path,
		Trace:   graph.Module("TracyBridge").Path,
	}
	tasks := []task.Task{
		slang.Compiler(),
		linuxPrebuilt,
		macOSPrebuilt,
		skiasdk.MacOSFramework(sdk.MacOSSkia, macOSPrebuilt.Name, bridges),
		sdk.DocumentationSources(graph, "sdk.documentation-sources"),
		docc.Site("sdk.docs", "sdk.documentation-sources"),
		androidPrebuilt,
		skia.Dawn(),
		windowsPrebuilt,
		swiftjava.Generator("android.generator"),
		androidjni.Bindings(graph.Module(androidjni.Module).Path, "android.bindings", "android.generator"),
		android.SDK(graph, "android.sdk", androidPrebuilt.Name, "android.bindings"),
		android.AAR(),
		android.Candidate(),
		android.Distribution(),
		androidstandalone.Bundle(),
		androidstandalone.Test("test.android-standalone.linux-x86_64", 0),
		androidsmoke.CLIEmulator(),
		androidsmoke.CLIDevice(),
		android.SDKConsumer(),
		android.ConsumerAPK("android.sdk-project"),
		android.Host(graph, "android.host", androidPrebuilt.Name, "android.bindings"),
		android.Project("android.project", "android.host"),
		androidsmoke.Emulator(),
		androidsmoke.SDKEmulator(),
		androidsmoke.SDKDevice(),
		androidsmoke.Device(),
		androidsmoke.Validation(),
		cef.Distribution("cef.linux-x86_64", role.Linux),
		cef.Distribution("cef.macos-arm64", role.MacOS),
		vulkan.Generate("vulkan.generate"),
		Generators[0].Check(),
		wayland.Baseline("wayland.libwayland-baseline"),
		wayland.SurfaceRelease("wayland.libwayland-1.25"),
		wayland.Current("wayland.libwayland-current"),
		wayland.Syntax(),
		wayland.Generate("wayland.generate"),
		Generators[1].Check(),
		wayland.GeneratorTests("test.wayland-generator.linux-x86_64"),
		winfixture.Task(),
		cxxinterop.Generate("swift-cxx-interop.generate"),
		Generators[2].Check(),
		windowsapi.Generate("windows.generate"),
		Generators[3].Check(),
		dxil.Generate("d3d12-shaders.generate", dxil.Scenes),
		Generators[4].Check(),
		spirv.Generate("gpu-view-shaders.generate", spirv.GPUView),
		Generators[5].Check(),
		dxil.Generate("gpu-view-d3d12-shaders.generate", dxil.GPUView),
		Generators[6].Check(),
	}
	lanes := Lanes(graph, test, linuxPrebuilt.Name, macOSPrebuilt.Name)
	// The builds the lanes run, then the default development runtime, so a
	// change that breaks it fails before anyone runs it (collider run adds
	// the other selections), then the lanes, one of which runs the runtime.
	laneTasks := testlane.Tasks(graph, lanes)
	isLane := func(t task.Task) bool {
		return slices.ContainsFunc(lanes, func(lane testlane.Lane) bool { return lane.Name == t.Name })
	}
	tasks = Merge(tasks, slices.DeleteFunc(slices.Clone(laneTasks), isLane))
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
		{"input", "NucleusInput"},
		{"geometry", "NucleusGeometry"},
		{"time", "TimeConversion"},
		{"paint", "NucleusGraphics"},
		{"frame", "FramePlanning"},
		{"app", "NucleusApp"},
		{"foundation", "FoundationClient"},
		{"synchronization", "NucleusSynchronization"},
		{"diagnostics", "NucleusDiagnostics"},
		{"resources", "ResourceOwnership"},
	} {
		// Native and portable closures differ when an adapter such as
		// Tracy is available only on native targets.
		roots := []string{fixture.module}
		switch fixture.id {
		case "app":
			roots = append(roots, "NucleusUI", "NucleusSynchronization")
		case "frame":
			roots = append(roots, "NucleusRendering", "NucleusTextMetrics")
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
			pkg := "Nucleus"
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
			packageName = "Nucleus"
		}
		binary := wasm.Command(fixture.id, source, packageName, closure)
		comparison := check.Comparison{
			Name: "test.wasm-" + fixture.id + "." + role.Linux, Source: source,
			Binary: binary.Name, Native: products, Target: binary.Target, Configuration: test.Name, Package: packageName,
		}
		tasks = append(tasks, binary, comparison.Task())
	}
	if test.Name == framework.Release.Name {
		applecontract.Attach(tasks, framework.Build{Graph: graph, Role: role.MacOS, Configuration: test})
		apple := framework.Build{Graph: graph, Role: role.MacOS, Configuration: sdkBuild, Skia: macOSPrebuilt.Name}
		linux := framework.Build{Graph: graph, Role: role.Linux, Configuration: sdkBuild, Skia: linuxPrebuilt.Name}
		tasks = append(tasks, apple.Tasks(sdk.Products(graph, framework.MacOS))...)
		tasks = Merge(tasks, linux.Tasks(sdk.Products(graph, framework.Linux)))
		tasks = append(tasks,
			applesdk.Slice(apple, macOSSlice.Task, macOSPrebuilt.Name), fixture.Consumer("sdk.consumer.macos-arm64", role.MacOS, macOSSlice.Task),
			linuxsdk.Slice(linux, linuxSlice.Task, linuxPrebuilt.Name), fixture.Consumer("sdk.consumer.linux-x86_64", role.Linux, linuxSlice.Task))
		// Windows CI gives the two whole-module NucleusUI compiles their
		// own runners. Sharing the tests group makes them contend for
		// memory and CPU on a single hosted Windows machine.
		windowsSDKConfiguration := sdkBuild
		windowsSDKConfiguration.Group = "sdk"
		windows := framework.Build{Graph: graph, Role: role.Windows, Configuration: windowsSDKConfiguration, Skia: windowsPrebuilt.Name}
		tasks = Merge(tasks, windows.Tasks(sdk.Products(graph, framework.Windows)))
		tasks = append(tasks, windowssdk.Slice(windows, windowsSlice.Task, windowsPrebuilt.Name),
			windowssdk.NativeConsumer("sdk.consumer.windows-x86_64", windowsSlice.Task))
		windowsReport := surface.Report(windows)
		macOSReport := surface.Report(apple)
		linuxReport := surface.Report(linux)
		tasks = append(tasks,
			macOSReport, release.Check(macOSSlice, macOSReport),
			linuxReport, release.Check(linuxSlice, linuxReport),
			windowsReport, release.Check(windowsSlice, windowsReport),
			release.Package(linuxPackage, linuxSlice, linuxReport.Name),
			release.Package(macOSPackage, macOSSlice, macOSReport.Name),
			release.Package(windowsPackage, windowsSlice, windowsReport.Name),
			release.Unified(SDKRelease, []string{macOSPackage, linuxPackage, windowsPackage}, "sdk.docs"),
			androidrelease.Candidate(AndroidRelease, SDKRelease))
		web := webframework.Resolve(modules.Declared())
		tasks = append(tasks, websdk.Task(websdk.Name), webport.Task(), webruntime.Task(),
			webkitbindings.Task(), webskia.Task(), webcompiler.Task(),
			web.Task(webframework.Frameworks), web.Task(webframework.Host),
			webrender.Task(web), webapp.Task(web), webgpuview.Task(), webapp.Candidate(AndroidRelease))
	}
	for index := range tasks {
		// The unified release consumes products of every platform. Keep
		// that wait off the platform producers' jobs.
		if slices.Contains([]string{SDKRelease, AndroidRelease, webapp.Release}, tasks[index].Name) {
			tasks[index].Role = role.Linux
			tasks[index].Group = release.AssemblyGroup
		}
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
	return "Nucleus"
}

// Group the standalone toolchains and the Wayland fixtures. Runtime
// assembly follows its framework configuration, including in debug.
var groups = map[string]string{
	"skia.prebuilt.android-arm64": "android", "android.generator": "android", "android.bindings": "android", "android.host": "android", "android.sdk": "android", "android.candidate": "android", "android.distribution": "android", "android.bundle": "android", "android.aar": "android", "android.sdk-project": "android", "android.project": "android",
	"test.wayland-generator.linux-x86_64": "tests", "wayland.libwayland-baseline": "tests",
	"wayland.libwayland-1.25":      "tests",
	"tracy.receivers.linux-x86_64": "tracy",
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
	{sanitizer: "address", name: "core-publication-lifetime", product: "UITests", suite: "NucleusFoundationPublicationStressTests"},
	{sanitizer: "address", name: "core-view-links", product: "UITests", suite: "ViewLinkTests"},
	{sanitizer: "address", name: "core-layout-lifetime", product: "UITests", suite: "RetainedLayoutTests"},
	{sanitizer: "address", name: "linux-dbus", product: "LinuxDBusTests", suite: "DBusConnectionTests"},
	{sanitizer: "address", name: "linux-accessibility-wire", product: "LinuxAccessibilityTests", suite: "AtSPIWireBoundaryTests"},
	{sanitizer: "address", name: "compositor-wayland-lifetime", product: "CompositorWaylandRuntimeTests", suite: "WaylandProtocolConformanceTests"},
	{sanitizer: "address", name: "compositor-wayland-release", product: "CompositorWaylandRuntimeTests", suite: "WaylandRuntimeReleaseTests"},
	{sanitizer: "address", name: "compositor-seat-open-failure", product: "CompositorInputTests", suite: "SeatSessionOwnershipTests"},
	{sanitizer: "address", name: "compositor-drm-lifecycle", product: "CompositorRendererLinuxTests", suite: "DrmOutputTests"},
	{sanitizer: "address", name: "shell-transfer-lifetime", product: "WindowClientPasteboardIntegrationTests", suite: "NucleusPlatformTransportStressTests"},
	{sanitizer: "address", name: "vulkan-borrows", product: "VulkanTests", suite: "VulkanBorrowTests"},
	{sanitizer: "undefined", name: "vulkan-borrows", product: "VulkanTests", suite: "VulkanBorrowTests"},
	{sanitizer: "undefined", name: "core-boundaries", product: "RendererVulkanTests", suite: "NucleusVulkanDmaBufTests"},
	{sanitizer: "undefined", name: "core-pixel-boundaries", product: "RenderModelTests", suite: "RawPixelBufferTests"},
	{sanitizer: "undefined", name: "linux-accessibility-numeric-boundaries", product: "LinuxAccessibilityTests", suite: "AtSPIWireBoundaryTests"},
	{sanitizer: "undefined", name: "compositor-layout-boundaries", product: "CompositorWaylandRuntimeTests", suite: "DmabufLayoutValidatorTests"},
	{sanitizer: "undefined", name: "compositor-wayland-release", product: "CompositorWaylandRuntimeTests", suite: "WaylandRuntimeReleaseTests"},
	{sanitizer: "undefined", name: "shell-wire-boundaries", product: "WindowClientInputIntegrationTests", suite: "NucleusDesktopTextInputWireTests"},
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
var appleGPUTests = []string{"GPUMetalTests", "RendererMetalTests", "GPUViewportTests", "MacPresentationTests"}

// metalTests render through whatever GPU the Mac has, a hosted runner's
// software one included, so they run on the host beside its drivers.
var metalTests = []string{"SkiaGraphiteTests"}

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

// The SDK's assembly: each native platform's own package, complete for that
// platform and built from nothing of the other, and the release that joins
// them with the documentation.
const (
	linuxPackage   = "sdk.package.linux"
	macOSPackage   = "sdk.package.macos"
	windowsPackage = "sdk.package.windows"

	// SDKRelease is the release a version of the public SDK repository
	// exposes.
	SDKRelease = "sdk.release"

	// AndroidRelease qualifies the same desktop package with the Android
	// descriptor and download under the additional Android checks.
	AndroidRelease = "sdk.android-release"
)

// Releases are the tasks whose outputs protected main publishes beyond the
// product store. Each qualifies on the checks of the targets of its scope
// and the shared ones. The SDK is for every native target, so a version
// follows only from a revision that passes on all of them. A run reproduces
// what a release reads before it publishes any.
var Releases = []string{SDKRelease, webapp.Release}

// EditorBuild is the build an editor on a host of the role works against:
// the role's release frameworks, which CI publishes.
func EditorBuild(name string) (framework.Build, error) {
	build := framework.Build{Graph: Graph(), Configuration: framework.Release, Role: name}
	switch name {
	case role.MacOS:
		build.Skia = skia.Prebuilt(skia.MacOS).Name
	case role.Linux:
		build.Skia = skia.Prebuilt(skia.Linux).Name
	default:
		return framework.Build{}, fmt.Errorf("no editor build for role %s", name)
	}
	return build, nil
}

// Lanes are every test, benchmark, and sanitizer run on both roles, with
// the tests built in test: Release, or Debug for a developer debugging.
func Lanes(graph framework.Graph, test framework.Configuration, linuxSkia, macOSSkia string) []testlane.Lane {
	macOS := framework.Build{Graph: graph, Configuration: test, Role: role.MacOS, Skia: macOSSkia}
	linux := func(configuration framework.Configuration) framework.Build {
		return framework.Build{Graph: graph, Configuration: configuration, Role: role.Linux, Skia: linuxSkia}
	}
	var lanes []testlane.Lane
	for _, suite := range suites(graph, framework.MacOS) {
		lane := testlane.Lane{
			Name: "test." + suite + "." + role.MacOS, Build: macOS, Suites: []string{suite},
			Metal: slices.Contains(metalTests, suite),
		}
		if slices.Contains(appleGPUTests, suite) {
			lane.Name = "test.apple-gpu." + suite + "." + role.MacOS
			lane.Hardware = "an Apple GPU family"
		}
		lanes = append(lanes, lane)
	}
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
			Selection: task.TestSelection{Skips: skips},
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
		// runners lack: it runs on hardware. Nucleus never renders on a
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
