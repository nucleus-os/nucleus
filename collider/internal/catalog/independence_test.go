package catalog

import (
	"encoding/json"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
)

// Follow actual reads in producer order. A body edit changes objects and
// products but preserves interfaces and binary modules. An interface edit
// exercises the wider invalidation bound.
func checkIndependentEdits(t *testing.T, baseline explain.Set) {
	tasks := withRelease(Tasks(framework.Release))
	const linux = ".linux-x86_64"
	const mac = ".macos-arm64"
	const android = "android.host"
	type row struct {
		path         string
		reach, leave []string
		signature    bool
	}
	tests := []row{
		{"frameworks/ui/Sources/BitmeadowUI/Layout/LayoutSolver.swift",
			[]string{android, "android.project", "framework.BitmeadowUI.release" + linux, "test.UITests" + linux, "test.UITests" + mac, "wasm.app", "sdk.slice.linux"},
			[]string{"framework.BitmeadowGeometry.release" + linux, "framework.Bitmeadow.release" + linux, "sdk.surface" + linux, "android.bindings"}, false},
		{"frameworks/ui/Sources/BitmeadowUI/Layout/LayoutValues.swift",
			[]string{android, "android.project", "framework.Bitmeadow.release" + linux, "test.UITests" + linux, "test.UITests" + mac, "wasm.app", "sdk.slice.linux", "sdk.slice.macos", "sdk.docs", "sdk.surface" + linux, "sdk.surface" + mac},
			[]string{"framework.BitmeadowGeometry.release" + linux, "android.bindings"}, true},
		// A compile keys on its plan and the code that executes one, so the
		// code that derives plans reaches the links it also holds alone.
		{"collider/internal/framework/compile.go",
			[]string{"test.UITests" + linux, "test.UITests" + mac},
			[]string{"framework.Bitmeadow.release" + linux, "framework.Bitmeadow.sdk" + mac, "framework.UITests.objects.release" + linux, "package.swift-system", "package.swift-binary-parsing", "android.generator", "android.bindings"}, true},
		{"collider/internal/compile/run.go",
			[]string{"framework.Bitmeadow.release" + linux, "framework.Bitmeadow.sdk" + mac, "framework.UITests.objects.release" + linux},
			[]string{"package.swift-system", "skia.prebuilt.linux-x86_64", "android.generator", "android.bindings"}, true},
		{"collider/internal/compile/macos/macos.go",
			[]string{"framework.Bitmeadow.sdk" + mac, "framework.Bitmeadow.release" + mac}, []string{"framework.Bitmeadow.release" + linux, "framework.UITests.objects.release" + linux}, true},
		{"collider/internal/packageinput/source.go", []string{"package.swift-system", "package.swift-binary-parsing", "framework.BinaryParsing.release" + linux}, []string{"framework.BitmeadowGeometry.release" + linux}, true},
		{"collider/internal/product/proof.go", nil, []string{"package.swift-system", "framework.Bitmeadow.release" + linux, "test.UITests" + linux, "sdk.slice.linux", "sdk.slice.macos"}, true},
		// The planner hands every run its paths. The layout names them, so
		// it reaches every task, and the planner that uses it reaches none.
		{"collider/internal/layout/layout.go",
			[]string{"package.swift-system", "framework.Bitmeadow.release" + linux, "framework.Bitmeadow.sdk" + mac, "skia.prebuilt.android-arm64", "android.generator", "android.bindings", "vulkan.generate", "sdk.release"},
			nil, true},
		{"collider/internal/plan/work.go", nil, []string{"package.swift-system", "framework.Bitmeadow.release" + linux, "android.bindings", "sdk.release"}, true},
		{"collider/internal/applesdk/apple.go",
			[]string{"sdk.slice.macos", "sdk.release-check" + mac, "sdk.package.macos", "sdk.release"},
			[]string{"sdk.slice.linux", "sdk.package.linux", "sdk.release-check" + linux, "sdk.symbols" + mac, "sdk.surface" + mac, "framework.Bitmeadow.sdk" + mac, "framework.Bitmeadow.release" + linux}, true},
		// A baseline is what one role's check compares with. The package
		// carries the interfaces its build measured, never the baseline.
		{"sdk/abi/linux-x86_64.api.json.gz",
			[]string{"sdk.release-check" + linux},
			[]string{"sdk.slice.linux", "sdk.slice.macos", "sdk.package.macos", "sdk.release-check" + mac, "sdk.surface" + linux, "sdk.surface" + mac}, false},
		{"sdk/abi/macos-arm64.abi.json.gz",
			[]string{"sdk.release-check" + mac},
			[]string{"sdk.slice.linux", "sdk.slice.macos", "sdk.package.linux", "sdk.release-check" + linux, "sdk.surface" + linux, "sdk.surface" + mac}, false},
		// The package carries the facades its products reach and the files
		// of its own directory. A test beside the facades stays in the
		// checkout, and each facade reaches only the slices that ship it,
		// so only the packages of those platforms.
		{"sdk/package/README.md",
			[]string{"sdk.slice.linux", "sdk.slice.macos", "sdk.package.linux", "sdk.package.macos", "sdk.release"},
			[]string{"sdk.surface" + linux, "sdk.surface" + mac, "framework.Bitmeadow.release" + linux, android}, false},
		{"sdk/Tests/ApplicationUmbrellaTests/ApplicationUmbrellaTests.swift",
			[]string{"test.ApplicationUmbrellaTests" + linux, "test.ApplicationUmbrellaTests" + mac},
			[]string{"sdk.slice.linux", "sdk.slice.macos", "sdk.docs", "sdk.surface" + linux, "framework.Bitmeadow.release" + linux, android}, true},
		{"sdk/Tests/DesktopTests/DesktopUmbrellaTests.swift",
			[]string{"test.DesktopTests" + linux},
			[]string{"sdk.slice.linux", "sdk.slice.macos", "sdk.docs", "framework.BitmeadowDesktop.release" + linux, android}, true},
		{"sdk/Sources/BitmeadowDesktop/BitmeadowDesktop.swift",
			[]string{"sdk.slice.linux", "sdk.package.linux", "sdk.symbols" + linux, "sdk.docs", "sdk.release", "sdk.surface" + linux, "test.DesktopTests" + linux},
			[]string{"sdk.slice.macos", "sdk.package.macos", "sdk.surface" + mac, "sdk.symbols" + mac, "framework.Bitmeadow.release" + linux, "test.ApplicationUmbrellaTests" + linux, android}, true},
		{"sdk/Sources/BitmeadowGPU/BitmeadowGPU.swift",
			[]string{"sdk.slice.linux", "sdk.slice.macos", "sdk.package.linux", "sdk.package.macos", "sdk.release", "sdk.surface" + linux, "sdk.surface" + mac, "test.apple-gpu.GPUViewportTests" + mac},
			[]string{"framework.Bitmeadow.release" + linux, "framework.Bitmeadow.sdk" + mac, "framework.BitmeadowDesktop.release" + linux, "runtime" + linux, android}, true},
		{"desktop/session/packaging/bitmeadow.pam.in",
			[]string{"shell.runtime" + linux}, []string{"runtime" + linux}, false},
		{"desktop/session/packaging/bitmeadow-wayland.desktop",
			[]string{"runtime" + linux}, []string{"shell.runtime" + linux}, false},
		{"desktop/shell/Sources/ShellRuntime/ShellHost+Bar.swift",
			[]string{"shell.runtime" + linux, "test.session-kms" + linux},
			[]string{"runtime" + linux, "framework.BitmeadowCompositor.release" + linux}, false},
		{"desktop/session/Sources/SessionSupervision/SessionSupervisor.swift",
			[]string{"runtime" + linux, "test.session-kms" + linux},
			[]string{"shell.runtime" + linux, "framework.BitmeadowShell.release" + linux}, false},
		{"desktop/control/Sources/ControlTransport/CompositorControlChannel.swift",
			[]string{"runtime" + linux, "test.ControlTransportTests" + linux},
			[]string{"test.ControlProtocolTests" + linux, "framework.ControlProtocol.release" + linux, "framework.BitmeadowSessionMessages.release" + linux}, true},
		{"integration-tests/public-source-contracts/Sources/PortableAuthoringClient/PortableAuthoringClient.swift",
			[]string{"test.PublicSourceContractTests" + linux},
			[]string{"framework.Bitmeadow.release" + linux, "framework.Bitmeadow.release" + mac, "wasm.app", android}, false},
		{"integration-tests/public-source-contracts/Sources/FoundationClient/FoundationClient.swift",
			[]string{"wasm.foundation", "test.wasm-foundation" + linux, "test.HeadlessFoundationTests" + linux, "test.HeadlessFoundationTests" + mac},
			[]string{"wasm.module.BitmeadowFoundation", "framework.BitmeadowFoundation.release" + linux, "framework.BitmeadowFoundation.release" + mac, "wasm.paint", android}, false},
		{"frameworks/presentation/Sources/BitmeadowPresentation/OutputDescriptor.swift",
			[]string{"framework.ControlProtocol.release" + linux, "framework.BitmeadowPresentation.release" + linux},
			[]string{"framework.BitmeadowFoundation.release" + linux, "test.HeadlessFoundationTests" + mac, "wasm.foundation", "wasm.paint", "wasm.input"}, true},
		{"frameworks/input/Sources/BitmeadowApplicationEvents/ApplicationInputEvent.swift",
			[]string{"test.WindowClientInputIntegrationTests" + linux},
			[]string{"wasm.input", "wasm.paint", "wasm.foundation", "framework.BitmeadowUI.release" + mac}, true},
		{"bindings/wayland/Sources/WaylandClientDispatch/Support/WaylandClientSupport.swift",
			[]string{"framework.BitmeadowShell.release" + linux, "test.WaylandClientTests" + linux, "test.LinuxHostIntegrationTests" + linux},
			[]string{"framework.BitmeadowCompositor.release" + linux, "framework.CompositorPolicy.library.release" + linux, "test.WaylandServerTests" + linux, "test.RenderServerRuntimeTests" + linux, android}, false},
		{"frameworks/ui/Sources/BitmeadowUI/Event.swift", []string{android, "android.project", "test.UITests" + linux}, []string{"framework.RenderModel.release" + linux, "framework.BitmeadowCompositor.release" + linux, "android.bindings"}, false},
		// A Linux implementation ships as source in the Linux package alone.
		{"platforms/linux/window-client/Sources/BitmeadowWindowClientWayland/EvdevKey.swift",
			[]string{"test.WindowClientInputIntegrationTests" + linux, "test.LinuxHostIntegrationTests" + linux, "sdk.slice.linux", "sdk.package.linux", "sdk.release"},
			[]string{"framework.BitmeadowInput.release" + linux, "framework.BitmeadowUI.release" + linux, "test.UITests" + linux, "test.MacHostTests" + mac, android, "wasm.input", "test.wasm-input" + linux,
				"sdk.slice.macos", "sdk.package.macos", "sdk.surface" + linux, "sdk.surface" + mac}, false},
		{"frameworks/foundation/Sources/ResourceOwnership/OwnedHandle.swift",
			[]string{"wasm.resources", "test.wasm-resources" + linux, "test.ResourceOwnershipTests" + mac, "test.LinuxPrimitivesTests" + linux},
			[]string{"wasm.synchronization", "wasm.diagnostics", "wasm.paint", "wasm.time", android}, false},
		{"frameworks/foundation/Sources/BitmeadowSynchronization/Lock.swift",
			[]string{"wasm.synchronization", "test.wasm-synchronization" + linux, "wasm.diagnostics", "test.wasm-diagnostics" + linux},
			[]string{"wasm.paint", "wasm.geometry", "wasm.input", "wasm.time"}, false},
		{"frameworks/foundation/Sources/BitmeadowDiagnostics/BitmeadowLogger.swift",
			[]string{"wasm.diagnostics", "test.wasm-diagnostics" + linux, "test.DiagnosticsTests" + linux, "test.DiagnosticsTests" + mac},
			[]string{"wasm.synchronization", "wasm.paint", "wasm.time"}, false},
		{"frameworks/graphics/Sources/BitmeadowGraphics/PaintPayload.swift",
			[]string{"wasm.module.BitmeadowGraphics", "wasm.paint", "test.wasm-paint" + linux, "test.RendererTests" + mac},
			[]string{"wasm.foundation", "wasm.module.BitmeadowGeometry", "wasm.module.BitmeadowInput", "wasm.input", "wasm.geometry", "wasm.time"}, false},
		{"frameworks/rendering/Sources/RenderModel/RetainedTreeStore.swift",
			[]string{"wasm.module.RenderModel", "wasm.frame", "test.wasm-frame" + linux, "test.RenderModelTests" + mac},
			[]string{"wasm.foundation", "wasm.paint", "wasm.module.BitmeadowComposition", "wasm.module.BitmeadowGraphics",
				"framework.BitmeadowFoundation.release" + linux, "test.HeadlessFoundationTests" + linux, "test.HeadlessFoundationTests" + mac}, false},
		{"frameworks/rendering/Sources/RenderModel/Planning/PresentationWalk.swift",
			[]string{"wasm.module.RenderModel", "wasm.frame", "test.wasm-frame" + linux, "test.FramePlanningTests" + mac},
			[]string{"wasm.foundation", "wasm.paint", "wasm.module.BitmeadowComposition"}, false},
		{"frameworks/rendering/Sources/FrameExecution/PreparedFrame.swift",
			[]string{android, "test.FrameExecutionTests" + linux, "test.RendererTests" + linux, "test.RendererTests" + mac, "test.CompositorRendererLinuxTests" + linux},
			[]string{"wasm.frame", "wasm.module.RenderModel", "test.wasm-frame" + linux, "test.FramePlanningTests" + linux}, false},
		{"frameworks/typography/Sources/BitmeadowTextMetrics/TextMetrics.swift",
			[]string{"wasm.module.BitmeadowTextMetrics", "wasm.frame", "test.UITests" + mac},
			[]string{"wasm.paint", "wasm.module.RenderModel", "test.FramePlanningTests" + linux}, false},
		{"frameworks/typography/Sources/BitmeadowTypography/TextSystem.swift",
			[]string{android, "android.project", "test.UITests" + mac, "test.UITests" + linux},
			[]string{"test.wasm-frame" + linux, "test.FramePlanningTests" + linux, "android.bindings"}, false},
		{"frameworks/rendering/Sources/DmaBufLayout/DrmFourcc.swift",
			[]string{"test.RendererVulkanTests" + linux, "test.CompositorWaylandRuntimeTests" + linux},
			[]string{android, "wasm.frame", "test.RendererTests" + mac, "test.FramePlanningTests" + linux}, false},
		{"platforms/web/qualification/browser/consumer.js",
			[]string{"test.wasm-app" + linux, "test.wasm-frame" + linux, "test.wasm-foundation" + linux},
			[]string{"wasm.frame", "wasm.foundation", "wasm.module.RenderModel", android}, false},
		{"platforms/web/qualification/browser/application.js",
			[]string{"test.wasm-app" + linux},
			[]string{"wasm.javascriptkit", "wasm.app", "test.wasm-frame" + linux, "test.wasm-input" + linux}, false},
		{"platforms/web/qualification/browser/bridge.js",
			[]string{"test.wasm-app" + linux},
			[]string{"wasm.javascriptkit", "wasm.app", "test.wasm-frame" + linux, "test.wasm-input" + linux}, false},
		{"integration-tests/wasm-app/main.swift",
			[]string{"wasm.app", "test.wasm-app" + linux},
			[]string{"wasm.javascriptkit", "wasm.module.BitmeadowApp", "framework.BitmeadowApp.release" + linux, "wasm.frame", android}, false},
		{"frameworks/typography/Sources/BitmeadowTextEditing/TextEditorModel.swift",
			[]string{android, "android.project", "wasm.module.BitmeadowTextEditing", "test.wasm-app" + linux, "test.TextEditingTests" + mac, "test.UITests" + linux},
			[]string{"wasm.frame", "framework.BitmeadowTypography.release" + mac, "framework.BitmeadowTextMetrics.release" + linux, "android.bindings"}, false},
		{"frameworks/ui/Sources/BitmeadowUI/DragDrop.swift",
			[]string{"wasm.module.BitmeadowUI", "wasm.app", "test.wasm-app" + linux, "test.UITests" + mac},
			[]string{"wasm.frame", "wasm.module.RenderModel", "wasm.input"}, false},
		{"integration-tests/wasm-frame/main.swift",
			[]string{"wasm.frame", "test.wasm-frame" + linux},
			[]string{"wasm.module.RenderModel", "framework.RenderModel.release" + linux, "wasm.paint", android}, false},
		{"integration-tests/wasm-paint/main.swift",
			[]string{"wasm.paint", "test.wasm-paint" + linux},
			[]string{"wasm.module.BitmeadowGraphics", "framework.BitmeadowGraphics.release" + linux, "wasm.input", "wasm.geometry", android}, false},
		{"frameworks/foundation/Sources/BitmeadowInput/PhysicalKey.swift",
			[]string{"framework.BitmeadowInput.release" + linux, "framework.BitmeadowInput.release" + mac, "wasm.input", "test.wasm-input" + linux},
			[]string{"framework.WaylandWire.release" + linux, "wasm.module.BitmeadowGraphics", "wasm.paint", "wasm.geometry", "test.wasm-geometry" + linux}, true},
		{"frameworks/foundation/Sources/TimeConversion/Nanoseconds.swift",
			[]string{"framework.TimeConversion.release" + linux, "framework.TimeConversion.release" + mac, "wasm.time", "test.wasm-time" + linux, "test.UITests" + linux, "test.MacHostTests" + mac},
			[]string{"framework.BitmeadowGeometry.release" + linux, "wasm.geometry", "wasm.input"}, true},
		{"frameworks/foundation/Sources/BitmeadowGeometry/Geometry.swift",
			[]string{"sdk.surface" + linux, "sdk.surface" + mac, "framework.BitmeadowGeometry.release" + linux, "framework.BitmeadowGeometry.release" + mac, "wasm.geometry", "test.wasm-geometry" + linux, "test.UITests" + linux},
			[]string{"framework.BitmeadowInput.release" + linux, "wasm.input", "test.wasm-input" + linux}, true},
		{"platforms/linux/presentation/Sources/BitmeadowDmaBuf/DmaBufImageFrame.swift",
			[]string{"sdk.surface" + linux}, []string{"sdk.surface" + mac}, true},
		{"integration-tests/wasm-geometry/main.swift",
			[]string{"wasm.geometry", "test.wasm-geometry" + linux},
			[]string{"framework.BitmeadowGeometry.release" + linux, "framework.BitmeadowGeometry.release" + mac, "wasm.input", "test.wasm-input" + linux, android}, false},
		{"integration-tests/wasm-input/main.swift",
			[]string{"wasm.input", "test.wasm-input" + linux},
			[]string{"framework.BitmeadowInput.release" + linux, "framework.BitmeadowInput.release" + mac, android}, false},
		{"platforms/macos/Sources/MacHost/MacVirtualKey.swift",
			[]string{"test.MacHostTests" + mac},
			[]string{"framework.BitmeadowInput.release" + mac, "framework.BitmeadowUI.release" + mac, "test.WindowClientInputIntegrationTests" + linux, android}, false},
		{"backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp", []string{"test.RendererTests" + linux, android}, []string{"framework.BitmeadowUI.release" + linux, "framework.RenderModel.release" + linux, "test.GPUCoreTests" + mac}, false},
		{"backends/skia/Sources/SkiaGraphiteBridge/Drawing.cpp",
			[]string{"test.RendererTests" + linux, android, "sdk.slice.linux", "sdk.slice.macos"},
			[]string{"sdk.symbols" + linux, "sdk.symbols" + mac, "framework.BitmeadowUI.release" + linux, "skia.prebuilt.linux-x86_64", "skia.prebuilt.macos-arm64", "skia.prebuilt.android-arm64"}, false},
		{"backends/skia/Sources/SkiaGraphiteBridge/DrawingPriv.hpp",
			[]string{"test.RendererTests" + linux, android, "sdk.slice.linux", "sdk.slice.macos"},
			[]string{"framework.RenderModel.release" + linux, "skia.prebuilt.linux-x86_64"}, false},
		{"collider/internal/android/host.go", []string{android, "android.project"}, []string{"android.generator", "android.bindings"}, true},
		{"platforms/android/Sources/AndroidJNI/AndroidHost.swift", []string{"android.bindings", android, "android.project"}, []string{"android.generator", "android.swift-java", "skia.prebuilt.android-arm64", "runtime" + linux}, false},
		{"platforms/android/Package.resolved", []string{"android.generator", "android.bindings", android, "android.project"}, []string{"skia.prebuilt.android-arm64"}, false},
		{"platforms/android/Sources/CapeSolis/CapeGuide.swift", []string{android, "android.project"}, []string{"android.sdk", "android.bindings"}, false},
		{"sdk/android/gradle/app/build.gradle.kts", []string{"android.distribution", "sdk.package.android", "sdk.release"}, []string{"sdk.package.linux", "sdk.package.macos", "sdk.package.web", "android.sdk", "android.aar"}, false},
		{"platforms/android/gradle/bitmeadow/src/debug/kotlin/cloud/bitmeadow/android/QualificationHost.kt", []string{"android.project"}, []string{"android.aar", "android.sdk"}, false},
		{"platforms/android/gradle/bitmeadow/src/main/kotlin/cloud/bitmeadow/android/BitmeadowHost.kt", []string{"android.project", "android.aar", "android.candidate"}, []string{"android.sdk"}, false},
		{"platforms/android/Sources/AndroidCore/Qualification/Controls.swift", []string{android, "android.project"}, []string{"android.sdk", "android.bindings"}, false},
		{"platforms/android/Sources/AndroidCore/Application/Entry.swift", []string{"android.sdk"}, []string{android, "android.project", "android.bindings"}, false},
		{"platforms/android/Sources/AndroidCore/AndroidHostCore.swift", []string{android, "android.project", "android.sdk"}, []string{"android.bindings", "android.generator", "runtime" + linux}, false},
		{"platforms/linux/system/Sources/LinuxReactor/LinuxHostReactor.swift",
			[]string{"runtime" + linux, "shell.runtime" + linux, "test.LinuxReactorTests" + linux},
			[]string{android, "android.bindings", "framework.Bitmeadow.release" + mac, "test.LinuxDBusTests" + linux}, false},
		{"platforms/android/Sources/AndroidPresentation/AndroidRenderEngine.swift", []string{android, "android.project"}, []string{"android.bindings", "runtime" + linux, "test.RendererVulkanTests" + linux}, false},
		{"bindings/vulkan/Tools/VulkanGen/Parser.swift", []string{"vulkan.generate"}, []string{android, "test.VulkanTests" + linux, "test.apple-gpu.GPUMetalTests" + mac, "test.apple-gpu.GPUViewportTests" + mac}, false},
		{"bindings/vulkan/Sources/VulkanC/vulkan/vulkan_core.h", []string{"vulkan.generate", android, "test.VulkanTests" + linux}, []string{"test.apple-gpu.GPUMetalTests" + mac, "test.apple-gpu.GPUViewportTests" + mac}, true},
		{"backends/vulkan/Sources/RendererVulkan/BitmeadowVulkanDmaBuf.swift", []string{"framework.BitmeadowCompositor.release" + linux, "test.LinuxHostIntegrationTests" + linux}, []string{android, "android.project", "test.RendererTests" + mac}, false},
		{"frameworks/gpu/Sources/GPUCore/Device.swift", []string{"test.GPUCoreTests" + mac, "test.apple-gpu.GPUMetalTests" + mac, "test.apple-gpu.GPUViewportTests" + mac}, []string{"sdk.surface" + linux, "sdk.surface" + mac, "test.apple-gpu.RendererMetalTests" + mac, "test.RendererTests" + mac, "framework.Renderer.release" + linux, android}, false},
		{"backends/vulkan/Sources/RendererVulkan/BitmeadowVulkanRequirements.swift", []string{android, "test.RendererVulkanTests" + linux}, []string{"test.RendererTests" + mac}, false},
		// Applications on a Mac compose with this. Neither renderer pulls in
		// the general GPU backend, and the GPU product needs neither.
		{"backends/metal/Sources/CompositionMetal/Composer.swift",
			[]string{"test.apple-gpu.CompositionMetalTests" + mac, "test.apple-gpu.RendererMetalTests" + mac, "test.apple-gpu.MacPresentationTests" + mac, "test.MacHostTests" + mac, "sdk.slice.macos"},
			[]string{"test.apple-gpu.GPUMetalTests" + mac, "framework.BitmeadowGPU.release" + mac, "framework.Renderer.release" + linux, android}, false},
		{"backends/metal/Sources/PaintingMetal/MetalFrameComposer.swift",
			[]string{"test.apple-gpu.RendererMetalTests" + mac, "test.apple-gpu.MacPresentationTests" + mac, "test.MacHostTests" + mac, "sdk.slice.macos"},
			[]string{"test.apple-gpu.CompositionMetalTests" + mac, "test.apple-gpu.GPUMetalTests" + mac, "framework.BitmeadowGPU.release" + mac, "framework.Renderer.release" + linux, android}, false},
		{"backends/metal/Sources/RendererMetal/MetalRenderGPU.swift",
			[]string{"test.apple-gpu.RendererMetalTests" + mac, "sdk.slice.macos"},
			[]string{"framework.BitmeadowGPU.release" + mac, "test.apple-gpu.GPUMetalTests" + mac, "sdk.surface" + mac, "framework.Renderer.release" + mac, "framework.Renderer.release" + linux, android}, false},
		{"backends/metal/Sources/GPUMetal/MetalDevice.swift",
			[]string{"test.apple-gpu.GPUMetalTests" + mac, "test.apple-gpu.GPUViewportTests" + mac, "sdk.slice.macos"},
			[]string{"test.apple-gpu.RendererMetalTests" + mac, "test.RendererTests" + mac, "framework.Renderer.release" + mac, "framework.MacHost.release" + mac, "framework.Renderer.release" + linux, android}, false},
		{"frameworks/graphics/Sources/BitmeadowGraphics/BufferValues.swift", []string{"framework.BitmeadowUI.release" + mac, "framework.BitmeadowUI.release" + linux, android}, []string{"android.bindings", "framework.WaylandWire.release" + linux}, true},
	}
	changed := make([]map[string]bool, len(tests))
	for i := range changed {
		changed[i] = map[string]bool{}
	}
	for _, task := range tasks {
		record := baseline[task.Name]
		var inputs identity.Inputs
		if err := json.Unmarshal(record.Inputs, &inputs); err != nil {
			t.Fatal(err)
		}
		for i, edit := range tests {
			for _, src := range inputs.Sources {
				if src.Path == edit.path {
					changed[i][task.Name] = true
				}
			}
			for _, read := range record.Reads {
				if !edit.signature && (read.Slot == "interface" || read.Slot == "contract" || read.Slot == "module") {
					continue
				}
				if changed[i][read.Producer] {
					changed[i][task.Name] = true
				}
			}
		}
	}
	for i, edit := range tests {
		check := func(names []string, want bool) {
			for _, name := range names {
				if _, ok := baseline[name]; !ok {
					t.Errorf("missing consumer %s", name)
				}
				if changed[i][name] != want {
					t.Errorf("%s reaches %s = %v, want %v", edit.path, name, !want, want)
				}
			}
		}
		check(edit.reach, true)
		check(edit.leave, false)
	}
}
