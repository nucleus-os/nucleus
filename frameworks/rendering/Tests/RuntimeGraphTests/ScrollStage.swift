import AppHostBundle
import Layers
import RenderHost
import ResourceTestSupport
@testable import RenderModel
import Testing

@testable import BitmeadowUI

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
    private let bundle: BitmeadowAppHostBundle
    let clock = ManualUIClock()
    private(set) var frameRequests = 0

    init(_ make: () -> View) throws {
        let host = SwiftResourceHost()
        store = RetainedTreeStore(resourceHost: host)
        bundle = BitmeadowAppHostBundle(resourceHost: host)
        let context = try Layers.Context(
            id: Layers.ContextID(rawValue: 7),
            commitSink: RenderCommitSink(
                store: store, resourceHost: host, runtimeHost: bundle.layersHost,
                requestFrame: {}))
        uiContext = UIContext(
            services: .inMemory(), resourceHostHandle: host.identity.rawValue,
            runtimeHost: bundle.layersHost, clock: clock.clock)
        let window = Application.withContexts(uiContext: uiContext, visualContext: context) {
            let content = make()
            let window = Window(title: "Scroll", frame: content.frame)
            window.setContentView(content)
            window.orderFront()
            return window
        }
        scene = WindowScene(windows: [window], uiContext: uiContext, visualContext: context)
        scene.setFrameRequestHandler { [unowned self] in frameRequests += 1 }
    }

    /// One UI frame, and the scene it hands the renderer.
    func frame(at time: UInt64) throws -> RenderSnapshot {
        let target = UIClock.Instant(rawValue: time)
        if target > clock.now { clock.advance(to: target) }
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: time))
        store.evaluateAnimations(atPresentationNs: time)
        let snapshot = try #require(store.publish())
        store.markPresented()
        return snapshot
    }

    /// Let time pass to `time` with a UI frame every 16 ms it asks for, as a
    /// host would run them. Returns how many ran.
    func run(from start: UInt64, to end: UInt64) async throws -> Int {
        var count = 0
        var time = start
        while time < end {
            time += 16
            let instant = UIClock.Instant(rawValue: Self.ms(time))
            if instant > clock.now { clock.advance(to: instant) }
            for _ in 0..<8 { await Task.yield() }
            guard uiContext.frameRequestPending else { continue }
            _ = try frame(at: Self.ms(time))
            count += 1
        }
        return count
    }

    /// What the renderer shows of `scene` at `time` with no further UI frame.
    func offset(_ scene: RenderSnapshot, at time: UInt64) throws -> Float {
        let sample = scene.samplingAnimations(at: time) ?? scene
        return sample.tree.layers.keys.compactMap { sample.tree.get($0) }
            .map { $0.effectiveScrollOffset().y }.max() ?? 0
    }
}
