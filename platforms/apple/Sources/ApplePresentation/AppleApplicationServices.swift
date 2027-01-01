import Metal
import Dispatch
package import BitmeadowApp
import AppHostBundle
import FrameExecution
import BitmeadowDiagnostics
package import Layers
import PaintingMetal
import RenderHost
import RenderModel
package import Renderer
package import RendererMetal
import TextBackend
package import BitmeadowUI
package import QuartzCore
import BitmeadowRendering
package import BitmeadowPresentation

/// The controller supplies window geometry, published content and pacing.
/// The output owns acquisition, rendering and retirement for that window.
@MainActor
package protocol AppleWindowOutput: AnyObject {
    nonisolated var gate: AppleTickGate { get }
    var onTick: (@MainActor (FrameTarget) -> Void)? { get set }
    func arm()
    func setVisible(_ visible: Bool)
    func replaceLayer(_ layer: CAMetalLayer)
    #if os(macOS)
    /// While the window's size moves, each size is laid out at once and its
    /// frame goes to whoever moves the window, to present in the transaction
    /// that moves it.
    func setTransitioning(_ active: Bool)
    /// Lay out the size just given now. True when the renderer will answer
    /// with a frame or with none.
    func layOutTransition() -> Bool
    /// The newest finished frame of the moving window, or nil once the window
    /// rests. Waiting holds the main thread for the answer to the last layout.
    func takeTransitionFrame(waiting: Bool) -> AppleTransitionFrame?
    /// A frame finished that nobody waited for.
    var onTransitionFrame: (@MainActor () -> Void)? { get set }
    #endif
    @discardableResult func resize(_ geometry: AppleWindowGeometry) -> Bool
    func setHeadroom(_ headroom: Float)
    /// Returns when the first of the scene's layer animations ends, which is
    /// the next the renderer needs of the UI.
    @discardableResult
    func publish(target: FrameTarget, contextID: UInt32, root: UInt64?, input: [UInt64])
        -> UInt64?
    func detach()
}

extension AppleWindowOutput {
    package func runFrame(_ target: FrameTarget, scene: WindowScene, window: Window) throws {
        guard scene.activationState != .disconnected else { return }
        let frame = try scene.runFrame(
            FrameTime(
                targetPresentationNanoseconds: target.presentationNanoseconds,
                deadlineNanoseconds: target.deadlineNanoseconds,
                refreshIntervalNanoseconds: target.refreshIntervalNanoseconds))
        guard scene.activationState != .disconnected else { return }
        let root = frame.published.visualContent.first {
            $0.id == window.id.rawValue && $0.visible && $0.rootLayerID != 0
        }?.rootLayerID
        if let end = publish(
            target: target, contextID: scene.visualContext.id.rawValue,
            root: root, input: frame.inputTimestampsNanoseconds)
        {
            scene.uiContext.requestFrame(at: end)
        }
    }
}

@MainActor
package final class AppleApplicationServices {
    private let resourceHost: SwiftResourceHost
    private let executor: AppleRenderExecutor
    private let store: RetainedTreeStore
    private var contexts: [UInt64: [RenderModel.ContextID]] = [:]
    private var roots: [UInt64: [UInt64]] = [:]
    private let hostBundle: BitmeadowAppHostBundle
    private let textSystem: TextSystem
    private let externalImages: AppleExternalImages

    private var awaitingCredit = Set<UInt64>()

    package convenience init?() {
        self.init { MetalFrameComposer($0, $1) }
    }

    /// The render thread calls `makeComposer` for each graphics context it brings
    /// up. What it returns draws the frames of the windows.
    package init?(
        makeComposer:
            @escaping @Sendable (
                MetalRenderGPU, FrameDriver
            ) -> (any FrameComposer<MetalFrameTarget>)?
    ) {
        let log = BitmeadowLogger(subsystem: "apple-presentation")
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
        executor = AppleRenderExecutor()
        self.hostBundle = BitmeadowAppHostBundle(resourceHost: resourceHost)
        self.textSystem = textSystem
        self.externalImages = AppleExternalImages(device: device, executor: executor)
        store.publicationWake = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for id in awaitingCredit { executor.send(.arm(id)) }
                awaitingCredit.removeAll(keepingCapacity: true)
            }
        }
        executor.start(
            device: device, resources: resourceHost, makeComposer: makeComposer)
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
                BitmeadowLogger(subsystem: "apple-presentation").error(
                    "scene \(sceneID) UI service failure: \(diagnostic)")
            })
    }

    package func makeOutput(
        id: UInt64, layer: CAMetalLayer,
        observe: (@Sendable (AppleTickGate.Stage) -> Void)? = nil
    ) -> (any AppleWindowOutput)? {
        guard executor.reserveWindow(id) else { return nil }
        return AppleOutput(
            id: id, layer: layer, device: externalImages.device, services: self, executor: executor,
            observe: observe)
    }

    func remove(_ id: UInt64) {
        awaitingCredit.remove(id)
        contexts[id] = nil
        roots[id] = nil
        executor.send(.detach(id))
    }

    /// A blocked window gets a new turn when the store returns credit.
    func publish(
        id: UInt64, generation: UInt64, target: FrameTarget, context: UInt32, root: UInt64?,
        input: [UInt64],
        headroom: Float
    ) -> Bool {
        contexts[id] = context == 0 ? [] : [RenderModel.ContextID(raw: context)]
        roots[id] = root.map { [$0] } ?? []
        store.evaluateAnimations(atPresentationNs: target.presentationNanoseconds)
        let start = ContinuousClock.now
        guard let scene = store.publishScene(rootContexts: contexts, rootLayers: roots) else {
            awaitingCredit.insert(id)
            // This executor retains one shared scene between batches.
            // Queued snapshots will return credit as the batch drains.
            let usage = store.snapshotUsage
            if usage.revisions == 1 && usage.pending == 0 { executor.send(.dropBaseline) }
            return false
        }
        if !awaitingCredit.isEmpty { awaitingCredit.remove(id) }
        let duration = start.duration(to: .now)
        var probe = WindowFrameProbe.capture?(id, input)
        probe?.sceneNs = UInt64(duration / .nanoseconds(1))
        probe?.queued = FrameTarget.nanoseconds(CACurrentMediaTime())
        executor.send(.publish(id, generation, scene, probe, headroom, target))
        return true
    }

    var nextAnimationEnd: UInt64? { store.nextAnimationEndNanoseconds }

    func settle(_ revision: UInt64) {
        if store.revision == revision { store.markPresented() }
    }

    /// The system is short of memory: have the renderer let go of what it can
    /// draw again.
    package func relieveMemory() { executor.send(.relieve) }

    /// Called only after the last foreground output has revoked admission.
    /// The render owner never waits on the UI thread to retire its queues.
    package func settleBeforeBackground() {
        let settled = DispatchSemaphore(value: 0)
        if executor.send(.settle(settled)) { settled.wait() }
    }

    package func whenStopped(_ reply: @escaping @MainActor @Sendable () -> Void) {
        executor.whenStopped(reply)
    }

    package func invalidate() {
        externalImages.invalidate()
        hostBundle.invalidate()
        executor.send(.stop)
    }
}
