// UI-side scene publication. All native GPU objects live on the render thread.
#if os(Windows)
package import NucleusApp
import AppHostBundle
import FrameExecution
import NucleusDiagnostics
package import Layers
import RenderHost
import RenderModel
import TextBackend
package import NucleusUI
package import WinSDK

@MainActor
package final class WindowsApplicationServices {
    private let resourceHost = SwiftResourceHost()
    private let store: RetainedTreeStore
    private let hostBundle: NucleusAppHostBundle
    private let textSystem = TextSystem()
    let bridge: WindowsRenderBridge
    private let graphics: WindowsGraphicsRequest
    private let externalImages: WindowsExternalImages
    private var contexts: [UInt64: [RenderModel.ContextID]] = [:]
    private var roots: [UInt64: [UInt64]] = [:]
    private var frames: [UInt64: WindowsTick] = [:]

    package init?(
        graphics: WindowsGraphicsRequest, probe: WindowsFrameProbe
    ) {
        guard
            let bridge = WindowsRenderBridge(probe: probe),
            SkiaTextLayoutBackend.install(in: textSystem)
        else { return nil }
        self.bridge = bridge
        self.graphics = graphics
        externalImages = WindowsExternalImages(bridge: bridge)
        store = RetainedTreeStore(resourceHost: resourceHost)
        store.publicationWake = { bridge.signalRenderWork() }
        hostBundle = NucleusAppHostBundle(resourceHost: resourceHost)
    }

    package func accepts(_ id: UInt64, tick: WindowsTick) -> Bool {
        bridge.current(id, tick.generation)
    }

    package var delivery: HANDLE { unsafe bridge.delivery }

    package func start() -> Bool { bridge.start(resources: resourceHost, graphics: graphics) }
    package func stop() { bridge.stop() }

    package func receive() -> WindowsReplies {
        let replies = bridge.receive()
        if let change = replies.device { externalImages.receive(change) }
        if replies.settled == store.revision { store.markPresented() }
        return replies
    }

    package func request(_ id: UInt64) { bridge.request(id) }

    /// The system is short of memory: have the renderer let go of what it can
    /// draw again.
    package func relieveMemory() { bridge.relieveMemory() }

    package func configure(
        _ id: UInt64, window: HWND, instance: HINSTANCE,
        width: Int32, height: Int32, scale: Double, interval: UInt64
    ) {
        let geometry = WindowsGeometry(
            window: UInt(bitPattern: window), instance: UInt(bitPattern: instance),
            width: width, height: height, scale: scale, interval: interval)
        bridge.configure(id, geometry)
    }

    package func remove(_ id: UInt64) {
        contexts[id] = nil
        roots[id] = nil
        frames[id] = nil
        bridge.remove(id)
    }

    package func stage(_ id: UInt64, tick: WindowsTick, contextID: UInt32, root: UInt64?) {
        guard bridge.current(id, tick.generation) else { return }
        contexts[id] = contextID == 0 ? [] : [.init(raw: contextID)]
        roots[id] = root.map { [$0] } ?? []
        frames[id] = tick
    }

    /// Publish what the staged frames changed. Returns when the first of the
    /// running layer animations ends, which is the next the renderer needs of
    /// the UI.
    package func publish() -> UInt64? {
        guard let time = frames.values.map({ $0.target.presentationNanoseconds }).max() else {
            return nil
        }
        let due = frames
        frames.removeAll()
        store.evaluateAnimations(atPresentationNs: time)
        guard let publication = store.publishScene(rootContexts: contexts, rootLayers: roots) else {
            bridge.releaseBaseline()
            return store.nextAnimationEndNanoseconds
        }
        bridge.publish(
            publication, frames: due, animated: store.hasActiveAnimations)
        return store.nextAnimationEndNanoseconds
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

    /// A scene's services, with the clipboard the host gives it.
    package func makeServices(
        for request: ScenePresentationRequest, pasteboard: any PasteboardAdapter
    ) -> UIHostServices {
        let sceneID = request.id.rawValue
        return UIHostServices(
            textSystem: textSystem,
            pasteboard: Pasteboard(adapter: pasteboard),
            imageSourceResolver: .directResourcesOnly,
            externalImages: externalImages,
            diagnosticSink: { diagnostic in
                NucleusLogger(subsystem: "windows-host").error(
                    "scene \(sceneID) UI service failure: \(diagnostic)")
            })
    }

    package func invalidate() {
        hostBundle.invalidate()
    }
}
#endif
