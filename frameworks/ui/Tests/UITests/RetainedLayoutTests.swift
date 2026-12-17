import Testing
import UITestSupport
@testable import NucleusUI

@MainActor
@Suite(.uiContext) struct RetainedLayoutTests {
    init() { installTestTextBackend() }

    private final class Probe: View {
        var measurements = 0
        var placements = 0
        var onMeasure: (() -> Void)?
        var onArrange: (() -> Void)?
        var desired = Size(width: 16, height: 12)

        override func measure(_ constraints: LayoutConstraints) -> Size {
            measurements += 1
            let action = onMeasure
            onMeasure = nil
            action?()
            return constraints.constrain(desired)
        }

        override func arrange(in rect: Rect) {
            placements += 1
            super.arrange(in: rect)
            let action = onArrange
            onArrange = nil
            action?()
        }
    }

    @Test func measurementAndDeliveryDeferEditsUntilThePassEnds() {
        let row = View(flow: .row, alignment: .start)
        let a = Probe()
        let b = Probe()
        let c = Probe()
        row.setArrangedBody { a }
        a.onMeasure = {
            row.addArrangedSubview(b)
            #expect(b.superview == nil)
            row.layoutIfNeeded()
        }
        a.onArrange = {
            row.addArrangedSubview(c)
            #expect(c.superview == nil)
            a.desired.width = 22
            a.invalidateIntrinsicContentSize()
        }
        row.frame = Rect(x: 10, y: 12, width: 90, height: 40)
        LayoutScheduler.run(roots: [row])
        #expect(row.arrangedSubviews.map(\.id) == [a.id, b.id, c.id])
        #expect(b.frame.origin.x == 22 && c.frame.origin.x == 38)
        #expect(a.placements == 2 && b.placements == 1 && c.placements == 1)
        #expect(!row.needsLayout && !a.needsIntrinsicContentSizeUpdate)
        #expect(!LayoutScheduler.hasPendingWork(roots: [row]))
    }

    @Test func mixedSlotsPreserveOrderAndManualContainersOwnTheirChildren() {
        let row = View(flow: .row, alignment: .start)
        let first = Probe()
        let last = Probe()
        let foreign = Probe()
        let overlay = View().frame(Rect(x: 2, y: 3, width: 12, height: 4))
        row.addArrangedSubview(first)
        row.addSubview(overlay)
        row.replaceForeignSubviews(with: [foreign])
        row.addArrangedSubview(last)
        row.setArrangedBody { [last, first] }
        row.setBody { overlay }
        let other = View()
        other.replaceForeignSubviews(with: [first])
        #expect(other.subviews.isEmpty)
        row.replaceForeignSubviews(with: [first])
        row.insertSubview(overlay, at: -1)
        row.insertSubview(first, at: Int.max)
        row.arrange(in: Rect(x: 5, y: 7, width: 100, height: 24))
        #expect(row.subviews.map(\.id) == [last.id, overlay.id, foreign.id, first.id])
        #expect(row.arrangedSubviews.map(\.id) == [last.id, first.id])
        #expect(foreign.frame.origin.x == 16 && first.frame.origin.x == 32)
        #expect(row.hitTest(Point(x: 25, y: 12)) === foreign)
        #expect(overlay.frame == Rect(x: 2, y: 3, width: 12, height: 4))
        row.replaceForeignSubviews(with: [])
        row.layoutIfNeeded()
        #expect(foreign.superview == nil && first.frame.origin.x == 16)
        let manual = Probe()
        manual.addSubview(overlay)
        row.setArrangedBody { manual }
        row.layoutIfNeeded()
        #expect(overlay.frame.origin == Point(x: 2, y: 3))
        #expect(manual.placements == 1 && overlay.layoutResult == nil)
    }

    @Test func defaultColumnsStretchOnceAndKeepCleanSiblingMeasurements() {
        let root = View(flow: .column)
        root.frame = Rect(x: 0, y: 0, width: 120, height: 100)
        var parent = root
        for _ in 1..<6 {
            let column = View(flow: .column)
            parent.addArrangedSubview(column)
            parent = column
        }
        let leaf = Probe()
        let sibling = Probe()
        parent.addArrangedSubview(leaf)
        root.addArrangedSubview(sibling)
        root.layoutIfNeeded()
        #expect(leaf.measurements == 1)
        #expect(leaf.frame.size == Size(width: 120, height: 12))
        sibling.desired.height = 24
        sibling.invalidateIntrinsicContentSize()
        root.layoutIfNeeded()
        #expect(leaf.measurements == 1)
        #expect(leaf.placements == 1)
        #expect(sibling.frame.size == Size(width: 120, height: 24))
        #expect(sibling.measurements == 2)
    }

    @Test func oneLeafSkipsCleanBranchesThroughDelivery() {
        let root = View(flow: .row, alignment: .start)
        root.frame = Rect(x: 0, y: 0, width: 8192, height: 16)
        var level = [root]
        for depth in 1...6 {
            var next: [View] = []
            for parent in level {
                for _ in 0..<4 {
                    let item: View = depth == 6 ? Probe() : View(flow: .row, alignment: .start)
                    var style = LayoutStyle(
                        flow: .row, width: .points(Double(8192 >> (2 * depth))), height: .points(16)
                    )
                    if depth == 6 { style.width = .points(1) }
                    item.layoutStyle = style
                    parent.addArrangedSubview(item)
                    next.append(item)
                }
            }
            level = next
        }
        let leaves = level.map { $0 as! Probe }
        root.layoutIfNeeded()
        let leaf = leaves.last!
        for width in [2.0, 1, 2] {
            leaf.layoutStyle.width = .points(width)
            root.layoutIfNeeded()
            root.layoutIfNeeded()
            #expect(leaf.frame.size.width == width)
        }
        #expect(leaf.placements == 4 && leaf.measurements == 4)
        #expect(leaves.dropLast().allSatisfy { $0.placements == 1 && $0.measurements == 1 })
    }

    @Test func visibilityAndDirectionInvalidateLayoutWithoutChangingLogicalPrecision() {
        let row = View(flow: .row, gap: 0.25, alignment: .start)
        let a = Probe()
        let b = Probe()
        row.setArrangedBody { [a, b] }
        row.arrange(in: Rect(x: 2, y: 5, width: 100.5, height: 20))
        a.layoutStyle.visibility = .hidden
        row.layoutIfNeeded()
        #expect(a.isHidden && b.frame.origin.x == 16.25)
        a.layoutStyle.visibility = .excluded
        row.layoutIfNeeded()
        #expect(a.frame.size == .zero && b.frame.origin.x == 0)
        a.layoutStyle.visibility = .visible
        row.layoutDirection = .rightToLeft
        row.layoutIfNeeded()
        #expect(a.frame.origin.x == 84.5 && b.frame.origin.x == 68.25)
        #expect(row.hitTest(Point(x: 86.6, y: 10)) === a)
        #expect(row.hitTest(Point(x: 86.4, y: 10)) === row)
        a.isHidden = true
        row.layoutIfNeeded()
        #expect(b.frame.origin.x == 84.5)
    }

    @Test func labelHeightAndLastBaselineFollowFinalWidth() throws {
        let row = View(flow: .row, alignment: .start)
        let label = Label("One two three four five six seven eight nine ten")
        label.lineBreakMode = .byWordWrapping
        label.numberOfLines = 12
        label.layoutStyle.width = .percent(1)
        row.addArrangedSubview(label)
        func resize(_ width: Double) throws -> LayoutResult {
            row.arrange(in: Rect(x: 0, y: 0, width: width, height: 300))
            let result = try #require(label.layoutResult)
            #expect(
                result.lastBaseline == label.frame.size.height - label.lastBaselineOffsetFromBottom)
            return result
        }
        let wide = try resize(400)
        let narrow = try resize(65)
        #expect(narrow.frame.size.height > wide.frame.size.height)
        #expect(try #require(narrow.lastBaseline) > #require(wide.lastBaseline))
        #expect(try resize(400) == wide)
    }

    @Test func cancelledAndReducedMotionRemovalsFinishExactlyOnce() {
        let root = View(flow: .column)
        let a = Probe()
        let b = Probe()
        root.setArrangedBody { [a, b] }
        root.arrange(in: Rect(x: 0, y: 0, width: 80, height: 60))
        var outcomes: [AnimationOutcome] = []
        func remove(_ view: View) {
            root.removeArrangedSubview(
                view, transition: .slideTrailingFade(), reflow: .animated(),
                completion: { outcomes.append($0) })
        }
        remove(a)
        remove(b)
        root.cancelLayoutTransitions()
        #expect(outcomes == [.cancelled, .cancelled])
        #expect(a.superview === root && b.frame.origin.y == 12)
        let initial = root.uiContext.environment
        defer { root.uiContext.updateEnvironment(initial) }
        root.uiContext.updateEnvironment(UIEnvironment(reducesMotion: true))
        remove(a)
        root.cancelLayoutTransitions()
        #expect(outcomes == [.cancelled, .cancelled, .skippedReducedMotion])
        #expect(a.superview == nil && b.frame.origin.y == 0)
    }

    @Test func reparentingAnExitingMemberCancelsItsOldMotion() {
        let source = View(flow: .column)
        let destination = View(flow: .row)
        let child = Probe()
        source.addArrangedSubview(child)
        let bounds = Rect(x: 0, y: 0, width: 80, height: 24)
        source.arrange(in: bounds)
        var outcomes: [AnimationOutcome] = []
        source.removeArrangedSubview(
            child, transition: .slideTrailingFade(duration: 0.1), reflow: .animated(),
            completion: { outcomes.append($0) })
        _ = source.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 1_000_000))
        _ = source.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 51_000_000))
        #expect(child.alphaValue < 1 && child.frame.origin.x > 0)
        destination.addArrangedSubview(child)
        destination.arrange(in: bounds)
        _ = source.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 201_000_000))
        #expect(child.superview === destination && source.arrangedSubviews.isEmpty)
        #expect(outcomes == [.cancelled])
        #expect(child.alphaValue == 1 && child.frame.origin.x == 0)
    }

    @Test func releasingAnOwnerCancelsActiveAndQueuedExits() {
        var owner: View? = View(flow: .column)
        weak let ref = owner
        var outcomes: [AnimationOutcome] = []
        for _ in 0..<2 {
            let child = Probe()
            owner?.addArrangedSubview(child)
            owner?.removeArrangedSubview(
                child, transition: .slideTrailingFade(), reflow: .animated(),
                completion: { outcomes.append($0) })
        }
        #expect(outcomes.isEmpty)
        owner = nil
        #expect(ref == nil)
        #expect(outcomes == [.cancelled, .cancelled])
    }

    @Test func removingOwnerDuringMeasurementKeepsOnlyTheCurrentPassAlive() {
        var root: View? = View(flow: .row)
        let child = Probe()
        weak let owner = root
        root?.addArrangedSubview(child)
        child.onMeasure = {
            root = nil
            #expect(owner != nil)
        }
        root?.arrange(in: Rect(x: 0, y: 0, width: 80, height: 24))
        #expect(owner == nil && child.superview == nil)
        #expect(child.placements == 1)
    }
}
