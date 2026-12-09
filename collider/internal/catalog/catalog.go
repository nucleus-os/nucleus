// Package catalog assembles every task Collider can resolve, producers before
// their consumers.
package catalog

import (
	"github.com/nucleus-os/nucleus/collider/internal/cef"
	"github.com/nucleus-os/nucleus/collider/internal/docc"
	"github.com/nucleus-os/nucleus/collider/internal/fixture"
	"github.com/nucleus-os/nucleus/collider/internal/generated"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
	"github.com/nucleus-os/nucleus/collider/internal/skiasdk"
	"github.com/nucleus-os/nucleus/collider/internal/swiftmanifest"
	"github.com/nucleus-os/nucleus/collider/internal/swifttest"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/vulkan"
	"github.com/nucleus-os/nucleus/collider/internal/wayland"
)

// Tasks returns the catalog in dependency order.
func Tasks() []task.Task {
	linuxPrebuilt := skia.Prebuilt(skia.Linux)
	macOSPrebuilt := skia.Prebuilt(skia.MacOS)
	producers := sdk.Producers{
		LinuxManifest: "swift-manifest.linux-x86_64",
		MacOSManifest: "swift-manifest.macos-arm64",
		LinuxSkia:     "sdk.skia-bundle.linux",
		MacOSSkia:     "sdk.skia-framework.macos",
	}
	return []task.Task{
		swiftmanifest.Task(producers.LinuxManifest, role.Linux),
		swiftmanifest.Task(producers.MacOSManifest, role.MacOS),
		linuxPrebuilt,
		macOSPrebuilt,
		skiasdk.LinuxBundle(producers.LinuxSkia, linuxPrebuilt.Name),
		skiasdk.MacOSFramework(producers.MacOSSkia, macOSPrebuilt.Name),
		sdk.Export("sdk.export", producers),
		fixture.Consumer("sdk.consumer.macos-arm64", role.MacOS, "sdk.export"),
		fixture.Consumer("sdk.consumer.linux-x86_64", role.Linux, "sdk.export"),
		docc.Site("sdk.docs", "sdk.export"),
		cef.Distribution("cef.linux-x86_64", role.Linux),
		cef.Distribution("cef.macos-arm64", role.MacOS),
		release.Release("sdk.release", "sdk.export", "sdk.docs"),
		release.Check("sdk.release-check.macos-arm64", role.MacOS, "sdk.release", ""),
		release.Check("sdk.release-check.linux-x86_64", role.Linux, "sdk.release", "sdk.release-check.macos-arm64"),
		vulkan.Generate("vulkan.generate"),
		generated.Check("vulkan.generated-check", "vulkan.generate", role.MacOS, []string{vulkan.Bindings}),
		wayland.Generate("wayland.generate"),
		generated.Check("wayland.generated-check", "wayland.generate", role.Linux, wayland.Roots),
		swifttest.Task(swifttest.Lane{
			Name: "test.core.macos-arm64", Role: role.MacOS, Products: macOSCoreTests,
			Manifest: producers.MacOSManifest, Skia: macOSPrebuilt.Name,
		}),
		// The suites that need an Apple GPU family, which hosted runners lack.
		swifttest.Task(swifttest.Lane{
			Name: "test.apple-gpu.macos-arm64", Role: role.MacOS, Products: appleGPUTests,
			Manifest: producers.MacOSManifest, Skia: macOSPrebuilt.Name,
		}),
	}
}

var macOSCoreTests = []string{
	"EngineGPUTests", "EngineShaderTypesTests", "EngineShadersTests",
	"NucleusAppTests", "NucleusDiagnosticsTests", "NucleusMacHostTests",
	"NucleusRenderHostTests", "NucleusRenderModelTests", "NucleusRendererTests",
	"NucleusRuntimeGraphTests", "NucleusSkiaGraphiteTests", "NucleusUIEmbedderTests",
	"NucleusUITests", "NucleusUmbrellaTests",
}

var appleGPUTests = []string{"EngineGPUMetalTests", "NucleusRendererMetalTests"}
