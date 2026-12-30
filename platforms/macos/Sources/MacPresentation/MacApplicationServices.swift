#if os(macOS)
import Metal
package import NucleusApp
import AppHostBundle
import FrameExecution
import NucleusDiagnostics
package import Layers
import PaintingMetal
import RenderHost
import RenderModel
package import Renderer
package import RendererMetal
import TextBackend
package import NucleusUI
package import QuartzCore
package import NucleusRendering
package import NucleusPresentation

/// The controller supplies window geometry, published content and pacing.
/// The output owns acquisition, rendering and retirement for that window.
@MainActor
package protocol MacWindowOutput: AnyObject {
    nonisolated var gate: MacTickGate { get }
    var timingDisplay: (id: UInt64, refresh: WindowFrameProbe.Refresh)? { get set }
    var onTick: (@MainActor (FrameTarget) -> Void)? { get set }
    func arm()
    func setVisible(_ visible: Bool)
    func resize(width: Double, height: Double, scale: Double, maximumFPS: Int)
    func setHeadroom(_ headroom: Float)
    /// Returns when the first of the scene's layer animations ends, which is
    /// the next the renderer needs of the UI.
    @discardableResult
    func publish(target: FrameTarget, contextID: UInt32, root: UInt64?, input: [UInt64])
        -> UInt64?
    func detach()
}

@MainActor
package final class MacApplicationServices {
    private let resourceHost: SwiftResourceHost
    private let executor: MacRenderExecutor
    private let store: RetainedTreeStore
    private var contexts: [UInt64: [RenderModel.ContextID]] = [:]
    private var roots: [UInt64: [UInt64]] = [:]
    private let hostBundle: NucleusAppHostBundle
    private let textSystem: TextSystem
    private let externalImages: MacExternalImages

    package convenience init?(wakeSink: any AsyncRenderWakeSink) {
        self.init(wakeSink: wakeSink) { MetalFrameComposer($0, $1) }
    }

    /// The render thread calls `makeComposer` for each graphics context it brings
    /// up. What it returns draws the frames of the windows.
    package init?(
        wakeSink: any AsyncRenderWakeSink,
        makeComposer:
            @escaping @Sendable (
                MetalRenderGPU, FrameDriver
            ) -> (any FrameComposer<MetalFrameTarget>)?
    ) {
        let log = NucleusLogger(subsystem: "mac-host")
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7),
            device.supportsFamily(.metal4)
        else {
            log.error("no Metal device with Apple7 and Metal 4 support")
            return nil
        }
        let textSystem = TextSystem()
        guard SkiaTextLayoutBackend.install(in: textSystem) else {
            log.error("conflicting Graphite text borrow provider")
            return nil
        }
        let resourceHost = SwiftResourceHost()
        self.resourceHost = resourceHost
        store = RetainedTreeStore(resourceHost: resourceHost)
        store.publicationWake = { wakeSink.signalRenderWork() }
        executor = MacRenderExecutor()
        self.hostBundle = NucleusAppHostBundle(resourceHost: resourceHost)
        self.textSystem = textSystem
        self.externalImages = MacExternalImages(device: device, executor: executor)
        executor.start(
            device: device, resources: resourceHost, wake: wakeSink, makeComposer: makeComposer)
    }

    package func makeContext() throws(PlatformAppHostError) -> Context {
        let sink = RenderCommitSink(
            store: store, resourceHost: resourceHost,
            runtimeHost: hostBundle.layersHost)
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

    package func makeOutput(
        id: UInt64, layer: CAMetalLayer,
        observe: (@Sendable (MacTickGate.Stage) -> Void)? = nil
    ) -> (any MacWindowOutput)? {
        guard executor.reserveWindow(id) else { return nil }
        return MacOutput(
            id: id, layer: layer, device: externalImages.device, services: self, executor: executor,
            observe: observe)
    }

    func remove(_ id: UInt64) {
        contexts[id] = nil
        roots[id] = nil
        executor.send(.detach(id))
    }

    /// Returns whether the scene must be published again, for want of room.
    func publish(
        id: UInt64, target: FrameTarget, context: UInt32, root: UInt64?, input: [UInt64],
        headroom: Float
    ) -> Bool {
        contexts[id] = context == 0 ? [] : [RenderModel.ContextID(raw: context)]
        roots[id] = root.map { [$0] } ?? []
        store.evaluateAnimations(atPresentationNs: target.presentationNanoseconds)
        let start = ContinuousClock.now
        guard let scene = store.publishScene(rootContexts: contexts, rootLayers: roots) else {
            if store.snapshotUsage.pending == 0 { executor.send(.dropBaseline) }
            return true
        }
        let duration = start.duration(to: .now)
        var probe = WindowFrameProbe.capture?(id, input)
        probe?.sceneNs = UInt64(duration / .nanoseconds(1))
        probe?.queued = FrameTarget.nanoseconds(CACurrentMediaTime())
        executor.send(.publish(id, scene, probe, headroom, target))
        return false
    }

    var nextAnimationEnd: UInt64? { store.nextAnimationEndNanoseconds }

    func settle(_ revision: UInt64) {
        if store.revision == revision { store.markPresented() }
    }

    /// The system is short of memory: have the renderer let go of what it can
    /// draw again.
    package func relieveMemory() { executor.send(.relieve) }

    package func whenStopped(_ reply: @escaping @MainActor @Sendable () -> Void) {
        executor.whenStopped(reply)
    }

    package func invalidate() {
        externalImages.invalidate()
        hostBundle.invalidate()
        executor.send(.stop)
    }
}
#endif
