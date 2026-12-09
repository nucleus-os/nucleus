// Package catalog assembles every task Collider can resolve, producers before
// their consumers.
package catalog

import (
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/android"
	"github.com/nucleus-os/nucleus/collider/internal/cef"
	"github.com/nucleus-os/nucleus/collider/internal/cxxinterop"
	"github.com/nucleus-os/nucleus/collider/internal/devruntime"
	"github.com/nucleus-os/nucleus/collider/internal/docc"
	"github.com/nucleus-os/nucleus/collider/internal/fixture"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/generated"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
	"github.com/nucleus-os/nucleus/collider/internal/skiasdk"
	"github.com/nucleus-os/nucleus/collider/internal/swiftmanifest"
	"github.com/nucleus-os/nucleus/collider/internal/swifttest"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/tracy"
	"github.com/nucleus-os/nucleus/collider/internal/vulkan"
	"github.com/nucleus-os/nucleus/collider/internal/wayland"
)

// Generators are the generators whose trees the checkout commits.
var Generators = []generated.Generator{
	{Name: "vulkan", Producer: "vulkan.generate", Role: role.MacOS, Roots: []string{vulkan.Bindings}},
	{Name: "wayland", Producer: "wayland.generate", Role: role.Linux, Roots: wayland.Roots},
	{Name: "swift-cxx-interop", Producer: "swift-cxx-interop.generate", Roots: []string{cxxinterop.Root}},
}

// Tasks returns the catalog in dependency order.
func Tasks() []task.Task {
	linuxPrebuilt := skia.Prebuilt(skia.Linux)
	macOSPrebuilt := skia.Prebuilt(skia.MacOS)
	androidPrebuilt := skia.Prebuilt(skia.Android)
	macOSSlice := release.Slice{Task: "sdk.slice.macos", Platform: sdk.MacOS}
	linuxSlice := release.Slice{Task: "sdk.slice.linux", Platform: sdk.Linux}
	tasks := []task.Task{
		swiftmanifest.Task(sdk.Linux.Declarations, role.Linux),
		swiftmanifest.Task(sdk.MacOS.Declarations, role.MacOS),
		linuxPrebuilt,
		macOSPrebuilt,
		skiasdk.LinuxBundle(sdk.Linux.Binary, linuxPrebuilt.Name),
		skiasdk.MacOSFramework(sdk.MacOS.Binary, macOSPrebuilt.Name),
		sdk.Slice(macOSSlice.Task, sdk.MacOS),
		sdk.Slice(linuxSlice.Task, sdk.Linux),
		fixture.Consumer("sdk.consumer.macos-arm64", role.MacOS, macOSSlice.Task),
		fixture.Consumer("sdk.consumer.linux-x86_64", role.Linux, linuxSlice.Task),
		docc.Site("sdk.docs", macOSSlice.Task),
		androidPrebuilt,
		android.Host("android.host", sdk.Linux.Declarations, androidPrebuilt.Name),
		android.Project("android.project", "android.host"),
		cef.Distribution("cef.linux-x86_64", role.Linux),
		cef.Distribution("cef.macos-arm64", role.MacOS),
		release.Release("sdk.release", []release.Slice{macOSSlice, linuxSlice}, "sdk.docs"),
		release.Check("sdk.release-check.macos-arm64", role.MacOS, macOSSlice),
		release.Check("sdk.release-check.linux-x86_64", role.Linux, linuxSlice),
		vulkan.Generate("vulkan.generate"),
		Generators[0].Check(),
		wayland.Generate("wayland.generate"),
		Generators[1].Check(),
		wayland.GeneratorTests("test.wayland-generator.linux-x86_64"),
		cxxinterop.Generate("swift-cxx-interop.generate"),
		Generators[2].Check(),
		swifttest.Task(swifttest.Lane{
			Name: "test.core.macos-arm64", Role: role.MacOS, Products: macOSCoreTests,
			Manifest: sdk.MacOS.Declarations, Skia: macOSPrebuilt.Name,
		}),
		// The suites that need an Apple GPU family, which hosted runners lack.
		swifttest.Task(swifttest.Lane{
			Name: "test.apple-gpu.macos-arm64", Role: role.MacOS, Products: appleGPUTests,
			Manifest: sdk.MacOS.Declarations, Skia: macOSPrebuilt.Name, Hardware: "an Apple GPU family",
		}),
		swifttest.Task(linuxLane(swifttest.Lane{
			Name: "test.core.linux-x86_64", Exclude: linuxExcludedTests,
			Selection: task.TestSelection{Skips: []string{"gpu(DRM|Loader|Headless)_"}},
			Tools:     []string{"at-spi2-core", "dbus-daemon"},
		}, linuxPrebuilt.Name)),
		// The Vulkan loader, linked and dispatching without a device.
		swifttest.Task(linuxLane(swifttest.Lane{
			Name: "test.gpu-loader.linux-x86_64", Products: []string{"NucleusCompositorRendererLinuxTests"},
			Selection: task.TestSelection{Filters: []string{"gpuLoader_"}},
		}, linuxPrebuilt.Name)),
		// Rendering on Mesa's software Vulkan driver.
		swifttest.Task(linuxLane(swifttest.Lane{
			Name: "test.gpu-headless.linux-x86_64", Products: []string{"NucleusCompositorRendererLinuxTests"},
			Selection: task.TestSelection{Filters: []string{"gpuHeadless_"}},
			Tools:     []string{"mesa-vulkan-drivers"},
		}, linuxPrebuilt.Name)),
		// GBM allocation and dma-buf import on a GPU's DRM render node, which
		// hosted runners lack: it runs on hardware.
		swifttest.Task(linuxLane(swifttest.Lane{
			Name: "test.gpu-drm.linux-x86_64", Products: []string{"NucleusCompositorRendererLinuxTests", "NucleusLinuxHostIntegrationTests"},
			Selection: task.TestSelection{Filters: []string{"gpuDRM_"}}, RenderNode: true, Hardware: "a GPU's DRM render node",
			Tools: []string{"mesa-vulkan-drivers"},
		}, linuxPrebuilt.Name)),
		wayland.Current("wayland.libwayland-current"),
		// The Wayland loopback suites again against the newest libwayland, so
		// the messages newer than the distribution's run rather than compile.
		swifttest.Task(linuxLane(swifttest.Lane{
			Name: "test.libwayland-current.linux-x86_64", Products: []string{"WaylandLoopbackTests"},
			Libraries: "wayland.libwayland-current",
		}, linuxPrebuilt.Name)),
	}
	// The default development runtime, so a change that breaks it fails
	// before anyone runs it; collider run adds the other selections.
	tasks = append(tasks, devruntime.Task(devruntime.Selection{}, sdk.Linux.Declarations, linuxPrebuilt.Name, LinuxTools), tracy.Task())
	// The release gate's stress suites, against optimized code.
	tasks = append(tasks, swifttest.Task(linuxLane(swifttest.Lane{
		Name: "test.release-gate.linux-x86_64", Release: true,
		Products: []string{"NucleusUITests", "NucleusWindowClientPasteboardIntegrationTests", "NucleusCompositorWaylandRuntimeTests"},
		Selection: task.TestSelection{Filters: []string{
			"NucleusFoundationPublicationStressTests", "NucleusFoundationLifecycleStressTests",
			"NucleusTextEditorStressTests", "NucleusCollectionStressTests",
			"NucleusPlatformTransportStressTests", "NucleusCompositorTransitionStressTests",
		}},
	}, linuxPrebuilt.Name)))
	// Benchmarks: each run is recorded against the sources of the products
	// it measured.
	for _, benchmark := range [][2]string{{"core", "NucleusHeadlessBenchmarks"}, {"linux", "NucleusLinuxBenchmarks"}} {
		tasks = append(tasks, swifttest.Task(linuxLane(swifttest.Lane{
			Name: "benchmark." + benchmark[0] + ".linux-x86_64", Executables: []string{benchmark[1]}, Measure: true,
		}, linuxPrebuilt.Name)))
	}
	for _, workload := range sanitized {
		lane := linuxLane(swifttest.Lane{
			Name:        "sanitize." + workload.sanitizer + "." + workload.name + ".linux-x86_64",
			Sanitizer:   workload.sanitizer,
			Executables: workload.executables,
		}, linuxPrebuilt.Name)
		if workload.product != "" {
			lane.Products = []string{workload.product}
			lane.Selection = task.TestSelection{Filters: []string{workload.suite}}
		}
		tasks = append(tasks, swifttest.Task(lane))
	}
	frameworks, err := framework.Tasks(framework.Foundation)
	if err != nil {
		// The declarations are constants, so a layering error is a
		// programming error the catalog's tests catch.
		panic(err)
	}
	tasks = append(tasks, frameworks...)
	for index := range tasks {
		if group, ok := groups[tasks[index].Name]; ok {
			tasks[index].Group = group
		}
	}
	return tasks
}

// groups place the tasks that build their own trees beside the lanes that
// build the same: the Android host's toolchain, the debug test lanes, and
// the development runtime's products.
var groups = map[string]string{
	"skia.prebuilt.android-arm64": "android", "android.host": "android", "android.project": "android",
	"test.wayland-generator.linux-x86_64": "tests", "wayland.libwayland-current": "tests",
	"runtime.debug.linux-x86_64": "runtime", "tracy.receivers.linux-x86_64": "runtime",
}

// sanitized are the workloads each sanitizer runs on Linux: a suite of a
// test product, or harness executables.
var sanitized = []struct {
	sanitizer, name, product, suite string
	executables                     []string
}{
	{sanitizer: "address", name: "wayland-resource-failure", product: "WaylandServerTests", suite: "WaylandResourceOwnershipTests"},
	{sanitizer: "address", name: "core-runtime-graph", product: "NucleusRuntimeGraphTests", suite: "NucleusRuntimeGraphTests"},
	{sanitizer: "address", name: "core-publication-lifetime", product: "NucleusUITests", suite: "NucleusFoundationPublicationStressTests"},
	{sanitizer: "address", name: "linux-dbus", product: "NucleusLinuxDBusTests", suite: "DBusConnectionTests"},
	{sanitizer: "address", name: "linux-accessibility-wire", product: "NucleusLinuxAccessibilityTests", suite: "AtSPIWireBoundaryTests"},
	{sanitizer: "address", name: "compositor-wayland-lifetime", product: "NucleusCompositorWaylandRuntimeTests", suite: "WaylandProtocolConformanceTests"},
	{sanitizer: "address", name: "compositor-seat-open-failure", product: "NucleusCompositorWaylandRuntimeTests", suite: "SeatSessionOwnershipTests"},
	{sanitizer: "address", name: "compositor-drm-lifecycle", product: "NucleusCompositorRenderRuntimeTests", suite: "RendererRetirementCoordinatorTests"},
	{sanitizer: "address", name: "shell-transfer-lifetime", product: "NucleusWindowClientPasteboardIntegrationTests", suite: "NucleusPlatformTransportStressTests"},
	{sanitizer: "undefined", name: "core-boundaries", product: "NucleusRendererVulkanTests", suite: "NucleusVulkanDmaBufTests"},
	{sanitizer: "undefined", name: "core-pixel-boundaries", product: "NucleusRenderModelTests", suite: "RawPixelBufferTests"},
	{sanitizer: "undefined", name: "linux-accessibility-numeric-boundaries", product: "NucleusLinuxAccessibilityTests", suite: "AtSPIWireBoundaryTests"},
	{sanitizer: "undefined", name: "compositor-layout-boundaries", product: "NucleusCompositorWaylandRuntimeTests", suite: "DmabufLayoutValidatorTests"},
	{sanitizer: "undefined", name: "shell-wire-boundaries", product: "NucleusWindowClientInputIntegrationTests", suite: "NucleusDesktopTextInputWireTests"},
	{sanitizer: "thread", name: "harnesses", executables: []string{
		"NucleusCoreThreadSanitizerHarness", "NucleusLinuxThreadSanitizerHarness",
		"NucleusRenderServerThreadSanitizerHarness", "NucleusShellThreadSanitizerHarness",
	}},
}

// LinuxTools are the Linux role's packages every Linux build of the root
// package compiles and links against.
var LinuxTools = []string{
	"libaudit-dev", "libc6-dev", "libdrm-dev", "libexpat1-dev", "libfontconfig1-dev", "libfreetype-dev",
	"libgbm-dev", "libinput-dev", "libpam0g-dev", "libseat-dev", "libstdc++-15-dev",
	"libsystemd-dev", "libudev-dev", "libvulkan-dev", "libwayland-dev", "libxcb-composite0-dev",
	"libxcb-ewmh-dev", "libxcb-icccm4-dev", "libxcb-res0-dev", "libxcb-xfixes0-dev",
	"libxcb1-dev", "libxkbcommon-dev", "pkgconf", "zlib1g-dev",
}

// linuxLane completes a Linux lane with the role's manifest, Skia prebuilt,
// and system packages.
func linuxLane(lane swifttest.Lane, skia string) swifttest.Lane {
	lane.Role = role.Linux
	lane.Manifest = "swift-manifest.linux-x86_64"
	lane.Skia = skia
	lane.Tools = append(slices.Clone(LinuxTools), lane.Tools...)
	return lane
}

// linuxExcludedTests are the test targets the Linux role does not build: the
// Apple and Android hosts'.
var linuxExcludedTests = []string{
	"EngineGPUMetalTests", "NucleusAndroidHostLifecycleTests", "NucleusMacHostTests",
	"NucleusRendererMetalTests",
}

var macOSCoreTests = []string{
	"EngineGPUTests", "EngineShaderTypesTests", "EngineShadersTests",
	"NucleusAppTests", "NucleusDiagnosticsTests", "NucleusMacHostTests",
	"NucleusRenderHostTests", "NucleusRenderModelTests", "NucleusRendererTests",
	"NucleusRuntimeGraphTests", "NucleusSkiaGraphiteTests", "NucleusUIEmbedderTests",
	"NucleusUITests", "NucleusUmbrellaTests",
}

var appleGPUTests = []string{"EngineGPUMetalTests", "NucleusRendererMetalTests"}
