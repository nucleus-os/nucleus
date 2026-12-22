import AppHostBundle
import Layers
import RenderHost
@testable import RenderModel
import Testing

@testable import NucleusUI

/// A window whose frames reach a retained tree as a renderer sees it, driven
/// by hand.
@MainActor
final class ScrollStage {
    private static let start: UInt64 = 5_000_000_000

    static func ms(_ milliseconds: UInt64) -> UInt64 {
        start + milliseconds * 1_000_000
    }

    let store: RetainedTreeStore
    let scene: WindowScene
    let uiContext: UIContext
    private let bundle: NucleusAppHostBundle

    init(_ make: () -> View) throws {
        let host = SwiftResourceHost()
        store = RetainedTreeStore(resourceHost: host)
        bundle = NucleusAppHostBundle(resourceHost: host)
        let context = try Layers.Context(
            id: Layers.ContextID(rawValue: 7),
            commitSink: RenderCommitSink(
                store: store, resourceHost: host, runtimeHost: bundle.layersHost,
                requestFrame: {}))
        uiContext = UIContext(
            services: .inMemory(), resourceHostHandle: host.identity.rawValue,
            runtimeHost: bundle.layersHost)
        let window = Application.withContexts(uiContext: uiContext, visualContext: context) {
            let window = Window(title: "Scroll")
            window.setContentView(make())
            window.orderFront()
            return window
        }
        scene = WindowScene(windows: [window], uiContext: uiContext, visualContext: context)
    }

    /// One UI frame, and the scene it hands the renderer.
    func frame(at time: UInt64) throws -> RenderSnapshot {
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: time))
        store.evaluateAnimations(atPresentationNs: time)
        let snapshot = try #require(store.publish())
        store.markPresented()
        return snapshot
    }

    /// What the renderer shows of `scene` at `time` with no further UI frame.
    func offset(_ scene: RenderSnapshot, at time: UInt64) throws -> Float {
        let sample = scene.samplingAnimations(at: time) ?? scene
        return sample.tree.layers.keys.compactMap { sample.tree.get($0) }
            .map { $0.effectiveScrollOffset().y }.max() ?? 0
    }
}
