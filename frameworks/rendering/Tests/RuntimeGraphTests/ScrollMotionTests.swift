import AppHostBundle
import Layers
import NucleusGeometry
import RenderHost
@testable import RenderModel
import Testing

@testable import NucleusUI

/// A scroll in motion belongs to the renderer once a UI frame has published
/// it: while the UI is busy the content and its indicator keep moving, no
/// further than what the UI has prepared.
@MainActor
@Suite struct ScrollMotionTests {
    private static let start: UInt64 = 5_000_000_000

    private static func ms(_ milliseconds: UInt64) -> UInt64 {
        start + milliseconds * 1_000_000
    }

    @MainActor
    private final class Stage {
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
    }

    /// The offset of the scrolled layer, and where the moving thumb lies.
    private func shown(_ scene: RenderSnapshot, at time: UInt64) throws -> (
        offset: Float, thumb: Float?
    ) {
        let sample = scene.samplingAnimations(at: time) ?? scene
        let layers = sample.tree.layers.keys.compactMap { sample.tree.get($0) }
        let offset = layers.map { $0.effectiveScrollOffset().y }.max() ?? 0
        let thumb = layers.first { layer in
            layer.animations.contains { $0.keyPath == .positionY }
        }
        return (offset, thumb?.effectivePosition().y)
    }

    @Test func aScrollKeepsMovingWhileTheUIIsBusy() throws {
        var scroll: ScrollView!
        let stage = try Stage {
            scroll = ScrollView()
            scroll.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            let document = View()
            document.frame = Rect(x: 0, y: 0, width: 200, height: 4000)
            scroll.documentView = document
            return scroll
        }
        _ = try stage.frame(at: Self.ms(0))
        scroll.setContentOffset(Point(x: 0, y: 2000), animated: true)
        let begun = try stage.frame(at: Self.ms(16))
        #expect(scroll.contentOffset.y > 0)

        // The renderer alone, for the rest of the motion.
        var last: Float = 0
        var lastThumb: Float = 0
        for step in 2...17 as ClosedRange<UInt64> {
            let now = try shown(begun, at: Self.ms(step * 16))
            #expect(now.offset >= last)
            if let thumb = now.thumb {
                #expect(thumb >= lastThumb)
                lastThumb = thumb
            }
            last = now.offset
        }
        #expect(last == 2000)
        #expect(lastThumb > 50)

        // A UI that returns finds the content where the renderer shows it.
        let shownThen = try shown(begun, at: Self.ms(100)).offset
        let resumed = try stage.frame(at: Self.ms(100))
        #expect(abs(Float(scroll.contentOffset.y) - shownThen) < 0.5)
        #expect(abs(try shown(resumed, at: Self.ms(100)).offset - shownThen) < 0.01)
        let ended = try stage.frame(at: Self.ms(400))
        #expect(scroll.contentOffset.y == 2000)
        #expect(scroll.interactionPhase == .idle)
        #expect(try shown(ended, at: Self.ms(400)).offset == 2000)
    }

    @Test func aScrollHoldsAtTheLastPreparedRow() throws {
        var list: ListView!
        let stage = try Stage {
            list = ListView()
            list.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            list.rowHeight = 20
            let context = list.uiContext
            list.makeRow = { context.construct { View() } }
            list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<1000)))
            return list
        }
        _ = try stage.frame(at: Self.ms(0))
        list.setContentOffset(Point(x: 0, y: 4000), animated: true)
        let begun = try stage.frame(at: Self.ms(16))
        let prepared = Float(list.preparedCoverage.bottom - 200)
        #expect(try shown(begun, at: Self.ms(200)).offset <= prepared + 0.01)
        #expect(abs(try shown(begun, at: Self.ms(200)).offset - prepared) < 0.01)

        // The next UI frame prepares where the motion is by then.
        let resumed = try stage.frame(at: Self.ms(200))
        #expect(try shown(resumed, at: Self.ms(200)).offset > prepared)
    }

    @Test func aTouchStopsTheContentWhereItIsShown() throws {
        var scroll: ScrollView!
        let stage = try Stage {
            scroll = ScrollView()
            scroll.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            let document = View()
            document.frame = Rect(x: 0, y: 0, width: 200, height: 40_000)
            scroll.documentView = document
            return scroll
        }
        _ = try stage.frame(at: Self.ms(0))
        for step in 1...4 as ClosedRange<UInt64> {
            _ = scroll.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: Self.ms(step * 8), scrollDeltaY: 30,
                    scrollSource: .finger,
                    scrollPhase: step == 1 ? .began : .changed))
        }
        _ = scroll.handleEvent(
            Event(type: .scrollWheel, timestampNanoseconds: Self.ms(33), scrollPhase: .ended))
        #expect(scroll.interactionPhase == .decelerating)
        let begun = try stage.frame(at: Self.ms(48))
        let stalled = try shown(begun, at: Self.ms(300)).offset
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel, timestampNanoseconds: Self.ms(300), scrollPhase: .mayBegin))
        #expect(scroll.interactionPhase == .idle)
        #expect(abs(Float(scroll.contentOffset.y) - stalled) < 0.5)
        let stopped = try stage.frame(at: Self.ms(316))
        #expect(abs(try shown(stopped, at: Self.ms(400)).offset - stalled) < 0.5)
    }
}
