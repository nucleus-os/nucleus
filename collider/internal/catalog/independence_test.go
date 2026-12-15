package catalog

import (
	"encoding/json"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/explain"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
)

// Follow actual reads in producer order. A body edit changes objects and
// products but preserves interfaces and binary modules. An interface edit
// exercises the wider invalidation bound.
func checkIndependentEdits(t *testing.T, baseline explain.Set) {
	tasks := Tasks(framework.Release)
	const linux = ".linux-x86_64"
	const mac = ".macos-arm64"
	const android = "android.host"
	type row struct {
		path         string
		reach, leave []string
		signature    bool
	}
	tests := []row{
		{"sdk-package/abi/linux-x86_64.api.json.gz",
			[]string{"sdk.slice.linux", "sdk.release-check" + linux, "sdk.release"},
			[]string{"sdk.slice.macos", "sdk.release-check" + mac, "sdk.surface" + linux, "sdk.surface" + mac}, false},
		{"sdk-package/abi/macos-arm64.abi.json.gz",
			[]string{"sdk.slice.macos", "sdk.release-check" + mac, "sdk.release"},
			[]string{"sdk.slice.linux", "sdk.release-check" + linux, "sdk.surface" + linux, "sdk.surface" + mac}, false},
		{"compositor/packages/session/nucleus.pam.in",
			[]string{"shell.runtime" + linux}, []string{"runtime" + linux}, false},
		{"compositor/packages/session/nucleus-wayland.desktop",
			[]string{"runtime" + linux}, []string{"shell.runtime" + linux}, false},
		{"shell/shell-kit/Sources/NucleusShellRuntime/ShellHost+Bar.swift",
			[]string{"shell.runtime" + linux, "test.session-kms" + linux},
			[]string{"runtime" + linux, "framework.NucleusCompositor.release" + linux}, false},
		{"platforms/linux/session/Sources/NucleusSession/SessionSupervisor.swift",
			[]string{"runtime" + linux, "test.session-kms" + linux},
			[]string{"shell.runtime" + linux, "framework.NucleusShell.release" + linux}, false},
		{"ipc/control-protocol/Sources/NucleusControlTransport/CompositorControlChannel.swift",
			[]string{"runtime" + linux, "test.NucleusControlTransportTests" + linux},
			[]string{"test.NucleusControlProtocolTests" + linux, "framework.NucleusControlProtocol.release" + linux, "framework.NucleusSessionMessages.release" + linux}, true},
		{"integration-tests/sdk-consumer/Sources/PortableAuthoringClient/PortableAuthoringClient.swift",
			[]string{"sdk.consumer" + linux, "sdk.consumer" + mac, "test.PublicSourceContractTests" + linux},
			[]string{"framework.Nucleus.release" + linux, "framework.Nucleus.release" + mac, "wasm.app", android}, false},
		{"integration-tests/public-source-contracts/Sources/FoundationClient/FoundationClient.swift",
			[]string{"wasm.foundation", "test.wasm-foundation" + linux, "test.HeadlessFoundationTests" + linux, "test.HeadlessFoundationTests" + mac},
			[]string{"wasm.module.NucleusFoundation", "framework.NucleusFoundation.release" + linux, "framework.NucleusFoundation.release" + mac, "wasm.paint", android}, false},
		{"frameworks/presentation/Sources/NucleusPresentation/OutputDescriptor.swift",
			[]string{"framework.NucleusControlProtocol.release" + linux, "framework.NucleusPresentation.release" + linux},
			[]string{"framework.NucleusFoundation.release" + linux, "test.HeadlessFoundationTests" + mac, "wasm.foundation", "wasm.paint", "wasm.input"}, true},
		{"frameworks/input/Sources/NucleusApplicationEvents/ApplicationInputEvent.swift",
			[]string{"test.NucleusWindowClientInputIntegrationTests" + linux},
			[]string{"wasm.input", "wasm.paint", "wasm.foundation", "framework.NucleusUI.release" + mac}, true},
		{"bindings/wayland/Sources/WaylandClientDispatch/Support/WaylandClientSupport.swift",
			[]string{"framework.NucleusShell.release" + linux, "test.WaylandClientTests" + linux, "test.NucleusLinuxHostIntegrationTests" + linux},
			[]string{"framework.NucleusCompositor.release" + linux, "framework.NucleusCompositorPolicy.library.release" + linux, "test.WaylandServerTests" + linux, "test.NucleusRenderServerRuntimeTests" + linux, android}, false},
		{"core/swift/Sources/NucleusUI/Event.swift", []string{"test.NucleusUITests" + linux}, []string{"framework.NucleusRenderModel.release" + linux, "framework.NucleusCompositor.release" + linux, android}, false},
		{"platforms/linux/window-client/Sources/NucleusWindowClientWayland/EvdevKey.swift",
			[]string{"test.NucleusWindowClientInputIntegrationTests" + linux, "test.NucleusLinuxHostIntegrationTests" + linux},
			[]string{"framework.NucleusInput.release" + linux, "framework.NucleusUI.release" + linux, "test.NucleusUITests" + linux, "test.NucleusMacHostTests" + mac, android, "wasm.input", "test.wasm-input" + linux}, false},
		{"foundation/Sources/NucleusResources/OwnedHandle.swift",
			[]string{"wasm.resources", "test.wasm-resources" + linux, "test.NucleusResourcesTests" + mac, "test.NucleusLinuxPrimitivesTests" + linux},
			[]string{"wasm.synchronization", "wasm.diagnostics", "wasm.paint", "wasm.time", android}, false},
		{"foundation/Sources/NucleusSynchronization/Lock.swift",
			[]string{"wasm.synchronization", "test.wasm-synchronization" + linux, "wasm.diagnostics", "test.wasm-diagnostics" + linux},
			[]string{"wasm.paint", "wasm.geometry", "wasm.input", "wasm.time"}, false},
		{"foundation/Sources/NucleusDiagnostics/NucleusLogger.swift",
			[]string{"wasm.diagnostics", "test.wasm-diagnostics" + linux, "test.NucleusDiagnosticsTests" + linux, "test.NucleusDiagnosticsTests" + mac},
			[]string{"wasm.synchronization", "wasm.paint", "wasm.time"}, false},
		{"frameworks/graphics/Sources/NucleusGraphics/PaintPayload.swift",
			[]string{"wasm.module.NucleusGraphics", "wasm.paint", "test.wasm-paint" + linux, "test.NucleusRendererTests" + mac},
			[]string{"wasm.foundation", "wasm.module.NucleusGeometry", "wasm.module.NucleusInput", "wasm.input", "wasm.geometry", "wasm.time"}, false},
		{"core/swift/Sources/NucleusRenderModel/RetainedTreeStore.swift",
			[]string{"wasm.module.NucleusRenderModel", "wasm.frame", "test.wasm-frame" + linux, "test.NucleusRenderModelTests" + mac},
			[]string{"wasm.foundation", "wasm.paint", "wasm.module.NucleusComposition", "wasm.module.NucleusGraphics"}, false},
		{"frameworks/rendering/Sources/NucleusFramePlanning/PresentationWalk.swift",
			[]string{"wasm.module.NucleusFramePlanning", "wasm.frame", "test.wasm-frame" + linux, "test.NucleusFramePlanningTests" + mac},
			[]string{"wasm.foundation", "wasm.paint", "wasm.module.NucleusRenderModel"}, false},
		{"frameworks/typography/Sources/NucleusTextMetrics/TextMetrics.swift",
			[]string{"wasm.module.NucleusTextMetrics", "wasm.frame", "test.NucleusUITests" + mac},
			[]string{"wasm.paint", "wasm.module.NucleusFramePlanning", "test.NucleusFramePlanningTests" + linux}, false},
		{"frameworks/typography/Sources/NucleusTypography/TextSystem.swift",
			[]string{"test.NucleusUITests" + mac, "test.NucleusUITests" + linux},
			[]string{"test.wasm-frame" + linux, "test.NucleusFramePlanningTests" + linux, android}, false},
		{"frameworks/rendering/Sources/NucleusDmaBufLayout/DrmFourcc.swift",
			[]string{"test.NucleusRendererVulkanTests" + linux, "test.NucleusCompositorWaylandRuntimeTests" + linux},
			[]string{android, "wasm.frame", "test.NucleusRendererTests" + mac, "test.NucleusFramePlanningTests" + linux}, false},
		{"platforms/web/qualification/consumer.js",
			[]string{"test.wasm-app" + linux, "test.wasm-frame" + linux, "test.wasm-foundation" + linux},
			[]string{"wasm.frame", "wasm.foundation", "wasm.module.NucleusRenderModel", android}, false},
		{"platforms/web/qualification/application.js",
			[]string{"test.wasm-app" + linux},
			[]string{"wasm.javascriptkit", "wasm.app", "test.wasm-frame" + linux, "test.wasm-input" + linux}, false},
		{"platforms/web/qualification/bridge.js",
			[]string{"test.wasm-app" + linux},
			[]string{"wasm.javascriptkit", "wasm.app", "test.wasm-frame" + linux, "test.wasm-input" + linux}, false},
		{"integration-tests/wasm-app/main.swift",
			[]string{"wasm.app", "test.wasm-app" + linux},
			[]string{"wasm.javascriptkit", "wasm.module.NucleusApp", "framework.NucleusApp.release" + linux, "wasm.frame", android}, false},
		{"frameworks/typography/Sources/NucleusTextEditing/TextEditorModel.swift",
			[]string{"wasm.module.NucleusTextEditing", "test.wasm-app" + linux, "test.NucleusTextEditingTests" + mac, "test.NucleusUITests" + linux},
			[]string{"wasm.frame", "framework.NucleusTypography.release" + mac, "framework.NucleusTextMetrics.release" + linux, android}, false},
		{"core/swift/Sources/NucleusUI/DragDrop.swift",
			[]string{"wasm.module.NucleusUI", "wasm.app", "test.wasm-app" + linux, "test.NucleusUITests" + mac},
			[]string{"wasm.frame", "wasm.module.NucleusRenderModel", "wasm.input"}, false},
		{"integration-tests/wasm-frame/main.swift",
			[]string{"wasm.frame", "test.wasm-frame" + linux},
			[]string{"wasm.module.NucleusRenderModel", "framework.NucleusRenderModel.release" + linux, "wasm.paint", android}, false},
		{"integration-tests/wasm-paint/main.swift",
			[]string{"wasm.paint", "test.wasm-paint" + linux},
			[]string{"wasm.module.NucleusGraphics", "framework.NucleusGraphics.release" + linux, "wasm.input", "wasm.geometry", android}, false},
		{"foundation/Sources/NucleusInput/PhysicalKey.swift",
			[]string{"framework.NucleusInput.release" + linux, "framework.NucleusInput.release" + mac, "wasm.input", "test.wasm-input" + linux},
			[]string{"framework.WaylandWire.release" + linux, "wasm.module.NucleusGraphics", "wasm.paint", "wasm.geometry", "test.wasm-geometry" + linux}, true},
		{"foundation/Sources/NucleusTime/Nanoseconds.swift",
			[]string{"framework.NucleusTime.release" + linux, "framework.NucleusTime.release" + mac, "wasm.time", "test.wasm-time" + linux, "test.NucleusUITests" + linux, "test.NucleusMacHostTests" + mac},
			[]string{"framework.NucleusGeometry.release" + linux, "wasm.geometry", "wasm.input"}, true},
		{"foundation/Sources/NucleusGeometry/Geometry.swift",
			[]string{"sdk.surface" + linux, "sdk.surface" + mac, "framework.NucleusGeometry.release" + linux, "framework.NucleusGeometry.release" + mac, "wasm.geometry", "test.wasm-geometry" + linux, "test.NucleusUITests" + linux},
			[]string{"framework.NucleusInput.release" + linux, "wasm.input", "test.wasm-input" + linux}, true},
		{"core/swift/Sources/NucleusDmaBuf/DmaBufImageFrame.swift",
			[]string{"sdk.surface" + linux}, []string{"sdk.surface" + mac}, true},
		{"integration-tests/wasm-geometry/main.swift",
			[]string{"wasm.geometry", "test.wasm-geometry" + linux},
			[]string{"framework.NucleusGeometry.release" + linux, "framework.NucleusGeometry.release" + mac, "wasm.input", "test.wasm-input" + linux, android}, false},
		{"integration-tests/wasm-input/main.swift",
			[]string{"wasm.input", "test.wasm-input" + linux},
			[]string{"framework.NucleusInput.release" + linux, "framework.NucleusInput.release" + mac, android}, false},
		{"platforms/macos/Sources/NucleusMacHost/MacVirtualKey.swift",
			[]string{"test.NucleusMacHostTests" + mac},
			[]string{"framework.NucleusInput.release" + mac, "framework.NucleusUI.release" + mac, "test.NucleusWindowClientInputIntegrationTests" + linux, android}, false},
		{"core/swift/Sources/NucleusSkiaGraphite/cxx/Graphite.cpp", []string{"test.NucleusRendererTests" + linux, android}, []string{"framework.NucleusUI.release" + linux, "framework.NucleusRenderModel.release" + linux, "test.GPUCoreTests" + mac}, false},
		{"core/swift/Sources/NucleusSkiaGraphite/cxx/Drawing.cpp",
			[]string{"test.NucleusRendererTests" + linux, android, "sdk.skia-bundle.linux", "sdk.skia-framework.macos"},
			[]string{"framework.NucleusUI.release" + linux, "skia.prebuilt.linux-x86_64", "skia.prebuilt.macos-arm64", "skia.prebuilt.android-arm64"}, false},
		{"core/swift/Sources/NucleusSkiaGraphite/cxx/DrawingPriv.hpp",
			[]string{"test.NucleusRendererTests" + linux, android, "sdk.skia-bundle.linux", "sdk.skia-framework.macos"},
			[]string{"framework.NucleusRenderModel.release" + linux, "skia.prebuilt.linux-x86_64"}, false},
		{"platforms/android/swift-jni/AndroidHost.swift", []string{"android.bindings", android, "android.project"}, []string{"skia.prebuilt.android-arm64", "runtime" + linux}, false},
		{"platforms/android/Package.resolved", []string{"android.bindings", android, "android.project"}, []string{"skia.prebuilt.android-arm64"}, false},
		{"platforms/android/swift-presentation/AndroidRenderEngine.swift", []string{android, "android.project"}, []string{"android.bindings", "runtime" + linux, "test.NucleusRendererVulkanTests" + linux}, false},
		{"bindings/vulkan/Tools/VulkanGen/Parser.swift", []string{"vulkan.generate"}, []string{android, "test.VulkanTests" + linux, "test.apple-gpu.GPUMetalTests" + mac, "test.apple-gpu.GPUViewportTests" + mac}, false},
		{"bindings/vulkan/Sources/VulkanC/vulkan/vulkan_core.h", []string{"vulkan.generate", android, "test.VulkanTests" + linux}, []string{"test.apple-gpu.GPUMetalTests" + mac, "test.apple-gpu.GPUViewportTests" + mac}, true},
		{"core/swift/Sources/NucleusRendererVulkan/NucleusVulkanDmaBuf.swift", []string{"framework.NucleusCompositor.release" + linux, "test.NucleusLinuxHostIntegrationTests" + linux}, []string{android, "android.project", "test.NucleusRendererTests" + mac}, false},
		{"frameworks/gpu/Sources/GPUCore/Device.swift", []string{"test.GPUCoreTests" + mac, "test.apple-gpu.GPUMetalTests" + mac, "test.apple-gpu.GPUViewportTests" + mac}, []string{"sdk.surface" + linux, "sdk.surface" + mac, "test.apple-gpu.NucleusRendererMetalTests" + mac, "test.NucleusRendererTests" + mac, "framework.NucleusRenderer.release" + linux, android}, false},
		{"core/swift/Sources/NucleusRendererVulkan/NucleusVulkanRequirements.swift", []string{android, "test.NucleusRendererVulkanTests" + linux}, []string{"test.NucleusRendererTests" + mac}, false},
		{"frameworks/graphics/Sources/NucleusGraphics/BufferValues.swift", []string{"framework.NucleusUI.release" + mac, "framework.NucleusUI.release" + linux, android}, []string{"android.bindings", "framework.WaylandWire.release" + linux}, true},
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
