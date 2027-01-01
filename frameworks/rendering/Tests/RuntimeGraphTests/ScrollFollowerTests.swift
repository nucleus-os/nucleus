import BitmeadowAnimation
import BitmeadowGeometry
@testable import RenderModel
import Testing

@testable import BitmeadowUI

/// What follows a scroll view matches its offset in every frame, whatever
/// moves the content and however long the application is busy.
@MainActor
@Suite struct ScrollFollowerTests {
    private struct Parts {
        var list: ListView
        var title: View
        var column: View
    }

    /// A sectioned list with a title above it, and a view that floats over it.
    private func stage() throws -> (ScrollStage, Parts) {
        var parts: Parts!
        let stage = try ScrollStage {
            let root = View()
            root.frame = Rect(x: 0, y: 0, width: 200, height: 240)
            let list = ListView()
            list.frame = Rect(x: 0, y: 40, width: 200, height: 200)
            list.rowHeight = 20
            list.sectionHeaderHeight = 30
            let context = list.uiContext
            list.makeRow = { context.construct { View() } }
            list.makeSectionHeader = {
                context.construct {
                    let header = View()
                    header.cornerRadius = 3
                    return header
                }
            }
            list.applySnapshot(
                try! CollectionSnapshot(
                    sections: (0..<100).map { section in
                        CollectionSection(
                            id: section,
                            items: (0..<10).map { CollectionItem(id: section * 10 + $0) })
                    }))
            let title = View()
            title.frame = Rect(x: 0, y: 0, width: 200, height: 40)
            title.setScrollEffects(
                [
                    ScrollEffect(
                        .opacity,
                        stops: [.init(offset: -50, value: 0.5), .init(offset: 450, value: 0)]),
                    ScrollEffect(
                        .scale, stops: [.init(offset: -100, value: 2), .init(offset: 0, value: 1)]),
                ], following: list)
            let column = View()
            column.frame = Rect(x: 0, y: 0, width: 10, height: 10)
            list.addFloatingSubview(column, for: .horizontal)
            root.addSubview(title)
            root.addSubview(list)
            parts = Parts(list: list, title: title, column: column)
            return root
        }
        return (stage, parts)
    }

    /// Check one moment of a published scene, and return its offset.
    @discardableResult
    private func check(_ scene: RenderSnapshot, at time: UInt64) throws -> Double {
        let sample = scene.samplingAnimations(at: time) ?? scene
        let layers = sample.tree.layers.values
        let containers = layers.filter { $0.presentation.linked[.scrollOffsetY] != nil }
        #expect(containers.count == 1)
        let clip = try #require(
            layers.first {
                $0.id != containers.first?.id && $0.effectiveScrollOffset().y != 0
            } ?? containers.first)
        let offset = Double(clip.effectiveScrollOffset().y)
        // The floating view scrolls with the document.
        #expect(containers.first?.effectiveScrollOffset().y == Float(offset))

        let headers = layers.filter {
            $0.presentation.linked[.positionY] != nil && $0.effectiveBounds().h == 30
                && $0.effectiveOpacity() > 0
        }
        // Each lies at its place, at the top, or against the next.
        let expected = Set(
            (0..<100).map { section -> Float in
                let own = Double(section) * 230
                return Float(max(own, min(offset, own + 200)))
            })
        for header in headers {
            let y = header.effectivePosition().y
            #expect(expected.contains { abs($0 - y) < 0.01 }, "\(y) at \(offset)")
        }
        let top = Float(max(0, min(offset, (offset / 230).rounded(.down) * 230 + 200)))
        #expect(headers.contains { abs($0.effectivePosition().y - top) < 0.01 })

        let title = try #require(layers.first { $0.presentation.linked[.scaleX] != nil })
        let progress = min(max(0, (offset + 50) / 500), 1)
        #expect(abs(title.effectiveOpacity() - Float(0.5 * (1 - progress))) < 0.001)
        let scale = 1 + min(max(0, -offset / 100), 1)
        #expect(abs(title.composedTransform().mapRect(0, 0, 1, 1).w - Float(scale)) < 0.001)
        return offset
    }

    /// Four samples of a trackpad flick, and the fingers lifting.
    private func flick(_ scroll: ScrollView, by distance: Double, at time: UInt64) {
        for step in 0..<4 as Range<UInt64> {
            _ = scroll.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(time + step * 8),
                    scrollDeltaY: distance, scrollSource: .finger,
                    scrollPhase: step == 0 ? .began : .changed))
        }
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(time + 25),
                scrollPhase: .ended))
    }

    @Test func everythingFollowsThroughAStallABounceAndAReversal() async throws {
        let (stage, parts) = try stage()
        let list = parts.list
        try check(try stage.frame(at: ScrollStage.ms(0)), at: ScrollStage.ms(0))

        // Let it prepare rows, without which content waits for the application.
        _ = try await stage.run(from: 0, to: 1_000)

        // Down, with one second of stall.
        list.setContentOffset(Point(x: 0, y: 400), animated: true)
        var scene = try stage.frame(at: ScrollStage.ms(1_016))
        var offsets: [Double] = []
        for time in stride(from: 1_016 as UInt64, through: 2_000, by: 7) {
            offsets.append(try check(scene, at: ScrollStage.ms(time)))
        }
        #expect(offsets.last == 400)
        try check(try stage.frame(at: ScrollStage.ms(2_000)), at: ScrollStage.ms(2_000))
        list.contentOffset.y = 200
        _ = try await stage.run(from: 2_000, to: 3_000)

        // Down again, then back past the top before it is there.
        list.setContentOffset(Point(x: 0, y: 380), animated: true)
        scene = try stage.frame(at: ScrollStage.ms(3_016))
        let turned = try check(scene, at: ScrollStage.ms(3_100))
        #expect(turned > 200 && turned < 380)
        _ = try stage.frame(at: ScrollStage.ms(3_100))
        flick(list, by: -60, at: 3_100)
        scene = try stage.frame(at: ScrollStage.ms(3_132))
        offsets = []
        for time in stride(from: 3_132 as UInt64, through: 8_000, by: 7) {
            offsets.append(try check(scene, at: ScrollStage.ms(time)))
        }
        #expect(offsets.min()! < -1, "it went past the top")
        #expect(offsets.last == 0, "and came back")
    }
}
