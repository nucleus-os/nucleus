#if os(macOS)
import Metal
package import NucleusApp
import NucleusAppHostBundle
import NucleusDiagnostics
package import NucleusLayers
import NucleusRenderHost
import NucleusRenderModel
import NucleusRenderer
import NucleusRendererMetal
import NucleusTextBackend
package import NucleusUI
package import QuartzCore
package import NucleusRendering
package import NucleusPresentation

/// The controller supplies window geometry, published content and pacing.
/// The output owns acquisition, rendering and retirement for that window.
@MainActor
package protocol MacWindowOutput: AnyObject {
    var isVisible: Bool { get }
    var presentsWithTransaction: Bool { get set }
    func resize(width: Double, height: Double, scale: Double)
    func setHeadroom(_ headroom: Float)
    func publish(contextID: UInt32, root: UInt64?, input: [UInt64])
    func render(at target: FrameTarget) -> (consumed: Bool, needsFrame: Bool)
    func waitForFrameSlot()
    func pauseSession()
    func resumeSession()
    func waitForIdle()
    func detach()
}

@MainActor
package final class MacApplicationServices {
    private let core: RenderCore<MetalRenderGPU>
    private let resourceHost: SwiftResourceHost
    private let retainedStore: RetainedTreeStore
    private let hostBundle: NucleusAppHostBundle
    private let textSystem: TextSystem
    private let externalImages: MacExternalImages

    package init?(wakeSink: any AsyncRenderWakeSink) {
        let log = NucleusLogger(subsystem: "mac-host")
        guard let device = MTLCreateSystemDefaultDevice(),
            let gpu = MetalRenderGPU(device: device)
        else {
            log.error("no Metal device with Apple7 and Metal 3 support")
            return nil
        }
        let textSystem = TextSystem()
        guard SkiaTextLayoutBackend.install(in: textSystem) else {
            log.error("conflicting Graphite text borrow provider")
            return nil
        }
        let resourceHost = SwiftResourceHost()
        let retainedStore = RetainedTreeStore(resourceHost: resourceHost)
        guard
            let core = RenderCore(
                gpu: gpu,
                store: retainedStore,
                resourceHost: resourceHost,
                asyncRenderWakeSink: wakeSink)
        else {
            log.error("Graphite cannot record on the Metal device")
            return nil
        }
        self.core = core
        self.resourceHost = resourceHost
        self.retainedStore = retainedStore
        self.hostBundle = NucleusAppHostBundle(resourceHost: resourceHost)
        self.textSystem = textSystem
        self.externalImages = MacExternalImages(core: core)
    }

    package func makeContext(requestFrame: @escaping @MainActor () -> Void)
        throws(PlatformAppHostError)
        -> Context
    {
        let sink = RenderCommitSink(
            store: retainedStore, resourceHost: resourceHost,
            runtimeHost: hostBundle.layersHost, requestFrame: requestFrame)
        do {
            return try Context(commitSink: sink)
        } catch {
            throw .contextUnavailable(String(describing: error))
        }
    }

    package func makeServices(
        for request: ScenePresentationRequest
    ) -> UIHostServices {
        let sceneID = request.id.rawValue
        return UIHostServices(
            textSystem: textSystem,
            pasteboard: Pasteboard(adapter: UnavailablePasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly,
            externalImages: externalImages,
            diagnosticSink: { diagnostic in
                NucleusLogger(subsystem: "mac-host").error(
                    "scene \(sceneID) UI service failure: \(diagnostic)")
            })
    }

    package func makeOutput(id: UInt64, layer: CAMetalLayer) -> any MacWindowOutput {
        MetalLayerPresenter(core: core, store: retainedStore, outputID: id, layer: layer)
    }

    package func invalidate() {
        externalImages.invalidate()
        hostBundle.invalidate()
    }
}
#endif
