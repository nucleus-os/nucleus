#if os(macOS)
import Metal
package import NucleusApp
import NucleusAppHostBundle
import NucleusDiagnostics
internal import NucleusLayers
import NucleusRenderHost
import NucleusRenderModel
import NucleusRenderer
import NucleusRendererMetal
import NucleusTextBackend
internal import NucleusUI
import QuartzCore

/// Product assembly owns the device and the matching text and image integrations.
@MainActor
package enum MacApplicationAssembly {
    package static func makeHost() -> (any PlatformAppHost)? {
        let wakeSink = MacRenderWakeSink()
        guard let services = MacApplicationServices(wakeSink: wakeSink) else { return nil }
        let host = NucleusMacHost(services: services)
        wakeSink.attach(host)
        return host
    }
}

@MainActor
final class MacApplicationServices {
    private let core: RenderCore<MetalRenderGPU>
    private let resourceHost: SwiftResourceHost
    private let retainedStore: RetainedTreeStore
    private let hostBundle: NucleusAppHostBundle
    private let textSystem: TextSystem
    private let externalImages: MacExternalImages

    init?(wakeSink: MacRenderWakeSink) {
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

    func makeContext(requestFrame: @escaping @MainActor () -> Void) throws(PlatformAppHostError)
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

    func makeServices(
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

    func makeOutput(id: UInt64, layer: CAMetalLayer) -> any MacWindowOutput {
        MetalLayerPresenter(core: core, store: retainedStore, outputID: id, layer: layer)
    }

    func invalidate() {
        externalImages.invalidate()
        hostBundle.invalidate()
    }
}
#endif
