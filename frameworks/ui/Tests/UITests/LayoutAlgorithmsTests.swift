import Testing
import UITestSupport
@testable import BitmeadowUI

@MainActor
@Suite(.uiContext) struct LayoutAlgorithmsTests {
    init() { installTestTextBackend() }

    private final class TextProbe: View, LayoutBaselineProviding {
        var onMeasure: (() -> Void)?
        var preferredWidth = 0.0
        var lineHeight = 16.0
        var wrappedHeight = 32.0
        var first = 10.0
        var descent = 6.0
        var widths: [Double] = []

        override func measure(_ constraints: LayoutConstraints) -> Size {
            onMeasure?()
            let width = min(preferredWidth, constraints.maxWidth)
            widths.append(width)
            return Size(width: width, height: width < preferredWidth ? wrappedHeight : lineHeight)
        }

        func layoutBaselines(for size: Size) -> LayoutBaselineMetrics {
            LayoutBaselineMetrics(firstFromTop: first, lastFromBottom: descent)
        }
    }

    private func fixed(_ width: Double, _ height: Double) -> LayoutStyle {
        LayoutStyle(width: .points(width), height: .points(height))
    }

    @discardableResult
    private func add(_ parent: View?, _ style: LayoutStyle, _ child: View = View()) -> View {
        child.layoutStyle = style
        parent?.addArrangedSubview(child)
        return child
    }

    @Test func prioritiesFollowTheAxisAndReassignOnlyTheRemainingSpace() {
        let root = add(nil, LayoutStyle(flow: .row))
        var style = fixed(40, 40)
        style.grow = 1
        style.shrink = 1
        let a = add(root, style)
        let b = add(root, style)
        let c = add(root, style)
        a.layoutStyle.horizontalPriorities = .init(hugging: 100, compressionResistance: 900)
        a.layoutStyle.maxWidth = .points(50)
        b.layoutStyle.horizontalPriorities.compressionResistance = 100
        b.layoutStyle.minWidth = .points(25)
        c.layoutStyle.verticalPriorities = .init(hugging: 100, compressionResistance: 100)
        func sizes(_ length: Double) -> [Double] {
            let row = root.layoutStyle.flow == .row
            LayoutSolver.layout(
                root,
                proposal: LayoutProposal(
                    width: LayoutAxis(definite: row ? length : 40),
                    height: LayoutAxis(definite: row ? 40 : length)))
            return [a, b, c].map {
                let size = $0.layoutResult!.frame.size
                return row ? size.width : size.height
            }
        }
        #expect(sizes(150) == [50, 50, 50])
        #expect(sizes(90) == [40, 25, 25])
        #expect(sizes(50) == [25, 25, 0])
        b.layoutStyle.horizontalPriorities.compressionResistance = 950
        #expect(sizes(50) == [10, 40, 0])
        root.layoutStyle.flow = .column
        #expect(sizes(90) == [40, 40, 10])
        #expect(sizes(150) == [40, 40, 70])
        c.layoutStyle.verticalPriorities = .init()
        #expect(sizes(150) == [50, 50, 50])
    }

    @Test func priorityTiesUseFlexWeightsWithinEachLine() {
        var container = LayoutStyle(flow: .row, width: .points(100))
        container.wrap = .wrap
        let root = add(nil, container)
        var style = fixed(30, 12)
        style.grow = 1
        let views = (0..<5).map { _ in add(root, style) }
        views[1].layoutStyle.grow = 3
        views[2].layoutStyle.horizontalPriorities.hugging = 500
        views[3].layoutStyle.horizontalPriorities.hugging = 500
        views[4].layoutStyle.grow = 0
        LayoutSolver.layout(root)
        #expect(views.map { $0.layoutResult!.frame.size.width } == [32.5, 37.5, 30, 70, 30])
        views[1].layoutStyle.horizontalPriorities.hugging = 500
        LayoutSolver.layout(root)
        #expect(views.map { $0.layoutResult!.frame.size.width } == [40, 30, 30, 70, 30])
    }

    @Test func insetsOverflowAndBaselinesCanChangeIndependentlyOfFrames() {
        let style = LayoutStyle(flow: .row, width: .points(30), height: .points(20))
        let root = add(nil, style)
        func changedIDs() -> [ViewID] {
            var ids: [ViewID] = []
            LayoutSolver.layout(root).forEach { view, _, _ in ids.append(view.id) }
            return ids
        }
        let group = add(root, style)
        let leaf = TextProbe()
        leaf.preferredWidth = 50
        leaf.lineHeight = 20
        leaf.first = 8
        add(group, LayoutStyle(), leaf)
        LayoutSolver.layout(root)
        let frame = root.layoutResult?.frame
        #expect(root.layoutResult?.overflow.right == 20)
        group.layoutStyle.padding = LayoutInsets(right: 2)
        #expect(changedIDs() == [group.id])
        leaf.first = 12
        leaf.invalidateIntrinsicContentSize()
        #expect(Set(changedIDs()) == [root.id, group.id, leaf.id])
        #expect(root.layoutResult?.firstBaseline == 12)
        leaf.preferredWidth = 60
        leaf.invalidateIntrinsicContentSize()
        #expect(Set(changedIDs()) == [root.id, group.id, leaf.id])
        #expect(root.layoutResult?.overflow.right == 30)
        #expect(root.layoutResult?.frame == frame)
        LayoutSolver.layout(root, proposal: LayoutProposal(direction: .rightToLeft))
        #expect(root.layoutResult?.overflow.left == 32)
        #expect(root.layoutResult?.overflow.right == 0)
    }

    @Test func equalSharesMatchFreshDistributionAcrossResizesAndEdits() {
        for flow in [LayoutFlow.row, .column] {
            let row = flow == .row
            let style = LayoutStyle(flow: flow, gap: 2.5)
            var share = row ? fixed(0, 16) : fixed(16, 0)
            share.grow = 1
            let root = add(nil, style)
            let children = (0..<3).map { _ in add(root, share, TextProbe()) }
            for (step, length) in [106.0, 105, 4, 80, 98, 103, 130, 91, 99].enumerated() {
                switch step {
                case 3: children[1].layoutStyle.grow = 2
                case 4: children[1].layoutStyle = share
                case 5: children[0].layoutStyle.visibility = .excluded
                case 6: children[0].layoutStyle = share
                case 7: root.insertSubview(children[2], at: 0)
                default: break
                }
                let offer = LayoutProposal(
                    width: LayoutAxis(definite: row ? length : 20),
                    height: LayoutAxis(definite: row ? 20 : length),
                    direction: step == 8 ? .rightToLeft : .leftToRight)
                let fresh = add(nil, style)
                for child in root.arrangedSubviews {
                    var limited = child.layoutStyle
                    // An explicit zero floor is equivalent but takes the general path.
                    limited.minWidth = .points(0)
                    add(fresh, limited, TextProbe())
                }
                LayoutSolver.layout(root, proposal: offer)
                LayoutSolver.layout(fresh, proposal: offer)
                #expect(root.layoutResult == fresh.layoutResult)
                #expect(
                    root.arrangedSubviews.map(\.layoutResult)
                        == fresh.arrangedSubviews.map(\.layoutResult))
            }
        }
    }

    @Test func fixedLinePreservesManualSlotsAndFallsBackAfterPartialPrefix() {
        let root = add(nil, LayoutStyle(flow: .row, gap: 1.5))
        let first = add(root, fixed(11, 14), TextProbe())
        let manual = View()
        root.addSubview(manual)
        let last = add(root, fixed(20, 12), TextProbe())
        let offer = LayoutProposal(
            width: LayoutAxis(definite: 30), height: LayoutAxis(definite: 20))
        LayoutSolver.layout(root, proposal: offer)
        #expect(last.layoutResult?.frame.x == 12.5)
        #expect(root.layoutResult?.overflow.right == 2.5)
        #expect(root.layoutResult?.firstBaseline == 10)
        #expect(root.layoutResult?.lastBaseline == 6)
        last.layoutStyle.margin = LayoutInsets(left: 3)
        LayoutSolver.layout(root, proposal: offer)
        #expect(last.layoutResult?.frame.x == 15.5)
        last.layoutStyle.margin = LayoutInsets()
        first.layoutStyle.width = .points(7)
        LayoutSolver.layout(root, proposal: offer)
        #expect(last.layoutResult?.frame.x == 8.5)
        #expect(root.layoutResult?.overflow.right == 0)
        #expect(manual.layoutResult == nil)
    }

    @Test func mixedFixedLineChoosesBaselinesInChildOrderAfterPartialInvalidation() {
        let root = add(nil, fixed(40, 60))
        let group = add(root, fixed(20, 20))
        let nested = TextProbe()
        nested.first = 7
        add(group, fixed(20, 20), nested)
        let leaf = add(root, fixed(20, 18), TextProbe())
        LayoutSolver.layout(root)
        #expect(root.layoutResult?.firstBaseline == 7)
        #expect(root.layoutResult?.lastBaseline == 32)
        root.insertSubview(leaf, at: 0)
        nested.descent = 3
        nested.invalidateIntrinsicContentSize()
        LayoutSolver.layout(root)
        #expect(root.layoutResult?.firstBaseline == 10)
        #expect(root.layoutResult?.lastBaseline == 35)
    }

    @Test func resizedLinesPreserveExactOffersAcrossBoundsAndTextEdits() {
        for percentages in [false, true] {
            for flow in [LayoutFlow.row, .column] {
                let row = flow == .row
                let style = LayoutStyle(flow: flow, gap: percentages ? 0 : 8)
                let root = add(nil, style)
                let probes = [TextProbe(), TextProbe(), TextProbe()]
                for (index, fraction) in [0.1, 0.2, 0.7].enumerated() {
                    var child = LayoutStyle()
                    let main: LayoutLength = percentages ? .percent(fraction) : .points(100)
                    child.width = row ? main : .auto
                    child.height = row ? .auto : main
                    child.grow = percentages ? 0 : 1
                    child.shrink = 1
                    if !percentages && index == 0 {
                        if row {
                            child.minWidth = .points(90)
                            child.maxWidth = .points(110)
                        } else {
                            child.minHeight = .points(90)
                            child.maxHeight = .points(110)
                        }
                    }
                    probes[index].preferredWidth = 99
                    add(root, child, probes[index])
                }
                let sweep = [286.0, 316, 346].flatMap { [$0.nextDown, $0, $0.nextUp] }
                for (step, length) in (sweep + sweep.reversed() + [1, 400, 1, 400]).enumerated() {
                    let offer = LayoutProposal(
                        width: LayoutAxis(definite: row ? length : 64),
                        height: LayoutAxis(definite: row ? 64 : length))
                    if step == 9 {
                        probes[1].preferredWidth = 130
                        probes[1].invalidateIntrinsicContentSize()
                        let before = probes.map(\.layoutResult)
                        _ = LayoutSolver.measure(root, proposal: offer)
                        #expect(probes.map(\.layoutResult) == before)
                    }
                    let fresh = add(nil, style)
                    let copies = probes.map { probe in
                        let copy = TextProbe()
                        copy.preferredWidth = probe.preferredWidth
                        return add(fresh, probe.layoutStyle, copy)
                    }
                    LayoutSolver.layout(root, proposal: offer)
                    LayoutSolver.layout(fresh, proposal: offer)
                    #expect(root.layoutResult == fresh.layoutResult)
                    #expect(probes.map(\.layoutResult) == copies.map(\.layoutResult))
                }
            }
        }
    }

    @Test func leafLineOffersAndChangesMatchFreshLayoutAcrossFanouts() {
        for count in [2, 3, 4, 7, 8, 9, 15, 16, 17, 32, 63, 64, 65] {
            let style = LayoutStyle(flow: .row, gap: 0.25)
            func make(_ step: Int) -> View {
                let root = add(nil, style)
                for i in 0..<count {
                    var rule = LayoutStyle(width: .points(16))
                    rule.grow = 1
                    rule.shrink = 1
                    if i == 0 { rule.minWidth = .points(12) }
                    if i == 1 { rule.visibility = .hidden }
                    let probe = TextProbe()
                    probe.preferredWidth = 17
                    probe.first = i == 0 && step >= 3 ? 14 : 9
                    add(root, rule, probe)
                }
                return root
            }
            let root = make(0)
            let children = root.arrangedSubviews
            let members = children + [root]
            for (step, unit) in [21.0, 11.125, 22, 19, 18.25, 7, 17.75].enumerated() {
                let key = LayoutProposal(
                    width: LayoutAxis(definite: unit * Double(count)),
                    height: LayoutAxis(definite: 18))
                let previous = members.map(\.layoutResult)
                if step == 2 {
                    _ = LayoutSolver.measure(root, proposal: key)
                    #expect(members.map(\.layoutResult) == previous)
                }
                if step == 3 {
                    (children[0] as! TextProbe).first = 14
                    children[0].invalidateIntrinsicContentSize()
                }
                let fresh = make(step)
                LayoutSolver.layout(fresh, proposal: key)
                let expected = fresh.arrangedSubviews + [fresh]
                var ids: [ViewID] = []
                LayoutSolver.layout(root, proposal: key).forEach { view, _, _ in
                    ids.append(view.id)
                }
                #expect(members.map(\.layoutResult) == expected.map(\.layoutResult))
                let edited = members.indices.filter { expected[$0].layoutResult != previous[$0] }
                #expect(ids == edited.map { members[$0].id })
            }
        }
    }

    @Test func directResizePreservesPublishedSiblingsAndRevokesLeafEligibility() {
        let root = add(nil, LayoutStyle(flow: .row))
        var rule = fixed(24, 16)
        rule.grow = 1
        rule.shrink = 1
        let first = add(root, rule)
        let probe = TextProbe()
        add(root, rule, probe)
        func offer(_ width: Double) -> LayoutProposal {
            LayoutProposal(width: LayoutAxis(definite: width), height: LayoutAxis(definite: 16))
        }
        LayoutSolver.layout(root, proposal: offer(64))
        LayoutSolver.layout(root, proposal: offer(80))
        let previous = first.layoutResult
        var observed = false
        probe.onMeasure = {
            observed = true
            #expect(first.layoutResult == previous)
        }
        LayoutSolver.layout(root, proposal: offer(96))
        probe.onMeasure = nil
        #expect(observed)
        #expect(first.layoutResult?.frame.size.width == 48)

        // A query consumes the edit queue without committing the new child.
        let inner = add(first, fixed(12, 8))
        _ = LayoutSolver.measure(root, proposal: offer(112))
        #expect(inner.layoutResult == nil)
        LayoutSolver.layout(root, proposal: offer(112))
        #expect(inner.layoutResult?.frame.size.width == 12)
        #expect(first.layoutResult?.frame.size.width == 56)
        var changes = 0
        LayoutSolver.layout(root, proposal: offer(112)).forEach { _, _, _ in changes += 1 }
        #expect(changes == 0)
    }

    @Test func nestedLineResizesRespectContainingBlocksAndCommitAfterMeasurement() {
        func make() -> [View] {
            let root = add(nil, LayoutStyle(flow: .row))
            let outer = LayoutStyle(flow: .row, width: .percent(0.7), height: .points(16))
            let group = add(root, outer)
            var limited = fixed(32, 16)
            limited.grow = 1
            limited.shrink = 1
            limited.maxWidth = .points(40)
            let first = add(group, limited)
            limited.maxWidth = .auto
            let second = add(group, limited)
            let probe = add(
                root, LayoutStyle(width: .percent(0.3), height: .points(16)), TextProbe())
            return [root, group, first, second, probe]
        }
        let live = make()
        let probe = live[4] as! TextProbe
        let threshold = 80.0 / 0.7
        let widths = [
            135.5, 105.75, threshold.nextDown, threshold, threshold.nextUp, 43.25,
            threshold.nextUp, threshold, threshold.nextDown, 135.5, 105.75,
        ]
        for (step, width) in widths.enumerated() {
            let proposal = LayoutProposal(
                width: LayoutAxis(definite: width), height: LayoutAxis(definite: 16),
                direction: step == 9 ? .rightToLeft : .leftToRight)
            let before = live.map(\.layoutResult)
            let fresh = make()
            LayoutSolver.layout(fresh[0], proposal: proposal)
            if step == 5 {
                _ = LayoutSolver.measure(live[0], proposal: proposal)
                #expect(live.map(\.layoutResult) == before)
            }
            var measured = false
            probe.onMeasure = {
                measured = true
                #expect(live.map(\.layoutResult) == before)
            }
            var delivered = [ViewID]()
            LayoutSolver.layout(live[0], proposal: proposal).forEach { child, _, _ in
                delivered.append(child.id)
            }
            probe.onMeasure = nil
            if step == 1 || step == 6 { #expect(measured) }
            #expect(live.map(\.layoutResult) == fresh.map(\.layoutResult))
            let expected = [2, 3, 1, 4, 0].filter { before[$0] != fresh[$0].layoutResult }
            #expect(delivered == expected.map { live[$0].id })
            LayoutSolver.layout(live[0], proposal: proposal).forEach { _, _, _ in
                Issue.record("Clean resize delivered a second change")
            }
        }
    }

    @Test func nestedSharesKeepFixedSubtreeOverflowAfterEditsAndEviction() {
        func make(_ width: Double) -> [View] {
            let root = add(nil, LayoutStyle(flow: .row))
            var share = fixed(0, 16)
            share.flow = .row
            share.grow = 1
            let left = add(root, share)
            let right = add(root, share)
            return [
                root, left, right, add(left, fixed(12, 12)), add(left, fixed(width, 12)),
                add(right, fixed(16, 12)),
            ]
        }
        let live = make(8)
        for (step, width) in [80.0, 80, 32, 79.5, 24, 99, 39].enumerated() {
            if step == 1 { live[4].layoutStyle.width = .points(10) }
            if step == 4 { live[1].evictLayoutCache() }
            let key = LayoutProposal(
                width: LayoutAxis(definite: width), height: LayoutAxis(definite: 16))
            let fresh = make(step == 0 ? 8 : 10)
            LayoutSolver.layout(live[0], proposal: key)
            LayoutSolver.layout(fresh[0], proposal: key)
            #expect(live.map(\.layoutResult) == fresh.map(\.layoutResult))
        }
    }

    @Test func fixedGridAndWrapMoveWithFlexibleSiblingUntilTheirOfferChanges() {
        func make(_ extent: Double) -> [View] {
            let root = add(nil, LayoutStyle(flow: .row))
            var growing = fixed(10, 16)
            growing.grow = 1
            let first = add(root, growing)
            var box = fixed(extent, 16)
            box.flow = .row
            box.wrap = .wrap
            let wrap = add(root, box)
            var cells = fixed(extent, 16)
            cells.grid = LayoutGrid(columns: [.fraction(1), .fraction(1)], autoRow: .fixed(12))
            let grid = add(root, cells)
            var span = fixed(12, 12)
            span.gridColumn = LayoutPlacement(span: 2)
            return [
                root, first, wrap, grid, add(wrap, fixed(12, 12)), add(wrap, fixed(10, 12)),
                add(grid, span),
            ]
        }
        let live = make(24)
        for (step, width) in [80.0, 101, 64, 80, 105, 72].enumerated() {
            if step == 3 {
                live[2].layoutStyle.width = .points(18)
                live[3].layoutStyle.width = .points(18)
            }
            let key = LayoutProposal(
                width: LayoutAxis(definite: width), height: LayoutAxis(definite: 16))
            let fresh = make(step < 3 ? 24 : 18)
            LayoutSolver.layout(live[0], proposal: key)
            LayoutSolver.layout(fresh[0], proposal: key)
            #expect(live.map(\.layoutResult) == fresh.map(\.layoutResult))
        }
    }

    @Test func nestedPercentagesSurviveLeafPromotionAndHiddenResize() {
        func make(_ step: Int) -> View {
            let root = add(nil, LayoutStyle(flow: .row))
            for i in 0..<2 {
                let rule = LayoutStyle(flow: .row, width: .percent(0.5), height: .points(20))
                let child = add(root, rule)
                if i == 0 || (2...3).contains(step) {
                    add(child, rule)
                    add(child, rule)
                }
            }
            if step == 3 { root.layoutStyle.visibility = .hidden }
            return root
        }
        let root = make(0)
        let second = root.arrangedSubviews[1]
        for (step, width) in [100.0, 95.25, 118, 90, 76, 110].enumerated() {
            if step == 2 {
                add(second, second.layoutStyle)
                add(second, second.layoutStyle)
            }
            if step == 4 { second.replaceArrangedSubviews(with: []) }
            root.layoutStyle.visibility = step == 3 ? .hidden : .visible
            let fresh = make(step)
            let key = LayoutProposal(
                width: LayoutAxis(definite: width), height: LayoutAxis(definite: 20))
            LayoutSolver.layout(root, proposal: key)
            LayoutSolver.layout(fresh, proposal: key)
            #expect(root.layoutResult == fresh.layoutResult)
            for (live, copy) in zip(root.arrangedSubviews, fresh.arrangedSubviews) {
                #expect(live.layoutResult == copy.layoutResult)
                #expect(
                    live.arrangedSubviews.map(\.layoutResult)
                        == copy.arrangedSubviews.map(\.layoutResult))
            }
        }
    }

    @Test func compactLinesRestoreHiddenEndsAndPatchFlexibleOperands() {
        let root = add(nil, LayoutStyle(flow: .row))
        let children = (0..<4).map { _ in add(root, fixed(20, 12)) }
        let offer = LayoutProposal(
            width: LayoutAxis(definite: 100), height: LayoutAxis(definite: 50))
        for step in 0...8 {
            switch step {
            case 1:
                children[1].layoutStyle.height = .points(18)
                root.layoutStyle.visibility = .hidden
            case 2:
                root.layoutStyle.visibility = .visible
                for child in children { child.layoutStyle.grow = 1 }
            case 3:
                children[2].layoutStyle.maxWidth = .points(21)
                children[0].layoutStyle.grow = 2
            case 4:
                children[1].layoutStyle.visibility = .excluded
            case 5:
                children[1].layoutStyle.visibility = .visible
                for child in children {
                    child.layoutStyle = LayoutStyle(width: .percent(0.25), height: .points(8))
                    child.layoutStyle.shrink = 1
                }
            case 6:
                children[0].layoutStyle.width = .percent(0.45)
                children[3].layoutStyle.minWidth = .points(18)
            case 7: children[2].layoutStyle.margin = LayoutInsets(left: 3)
            case 8: root.replaceArrangedSubviews(with: Array(children.suffix(2)))
            default: break
            }
            let fresh = add(nil, root.layoutStyle)
            for child in root.arrangedSubviews { add(fresh, child.layoutStyle) }
            LayoutSolver.layout(root, proposal: offer)
            LayoutSolver.layout(fresh, proposal: offer)
            #expect(root.layoutResult == fresh.layoutResult)
            #expect(
                root.arrangedSubviews.map(\.layoutResult)
                    == fresh.arrangedSubviews.map(\.layoutResult))
        }
    }

    @Test func stretchedBreaksMatchFreshTextAtBothEdges() {
        func make(_ first: Double) -> View {
            let root = View(flow: .row, wrap: .wrap)
            root.layoutStyle.alignContent = .stretch
            for width in [first, 40, 30, 50] {
                let probe = TextProbe()
                probe.preferredWidth = width
                root.addArrangedSubview(probe)
            }
            return root
        }
        let root = make(45)
        let widths = [
            90.0, 89, 85.0.nextUp, 85, 85.0.nextDown, 90, 115.0.nextDown, 115, 116, 105, 106,
        ]
        for (i, width) in widths.enumerated() {
            if i == 9 {
                let first = root.arrangedSubviews[0] as! TextProbe
                first.preferredWidth = 68
                first.invalidateIntrinsicContentSize()
            }
            let fresh = make(i >= 9 ? 68 : 45)
            let key = LayoutProposal(
                width: LayoutAxis(definite: width), height: LayoutAxis(definite: 120),
                environmentRevision: i == 10 ? 1 : 0)
            LayoutSolver.layout(root, proposal: key)
            LayoutSolver.layout(fresh, proposal: key)
            #expect(root.layoutResult == fresh.layoutResult)
            #expect(
                root.arrangedSubviews.map(\.layoutResult)
                    == fresh.arrangedSubviews.map(\.layoutResult))
        }
    }

    @Test func gridRetainsSaturatedContributionsAcrossViewportChanges() {
        func make(_ first: Double, _ track: LayoutTrack) -> View {
            var style = LayoutStyle()
            style.grid = LayoutGrid(columns: [track, .fraction(1)])
            let root = add(nil, style)
            for width in [first, 25, 50, 35] {
                let probe = TextProbe()
                probe.preferredWidth = width
                add(root, LayoutStyle(), probe)
            }
            return root
        }
        for track in [
            LayoutTrack.bounded(minimum: 10, maximum: 65), .percent(0.4), .fraction(1),
        ] {
            let live = make(90, track)
            for (step, width) in [150.0, 200, 125, 210, 155].enumerated() {
                if step == 2 {
                    let first = live.arrangedSubviews[0] as! TextProbe
                    first.preferredWidth = 25
                    first.invalidateIntrinsicContentSize()
                }
                let key = LayoutProposal(width: LayoutAxis(definite: width))
                let fresh = make(step < 2 ? 90 : 25, track)
                LayoutSolver.layout(live, proposal: key)
                LayoutSolver.layout(fresh, proposal: key)
                #expect(live.layoutResult == fresh.layoutResult)
                #expect(
                    live.arrangedSubviews.map(\.layoutResult)
                        == fresh.arrangedSubviews.map(\.layoutResult))
            }
        }
    }

    @Test func scaledShrinkLimitsAndFractionalGrowFreeze() {
        let root = add(nil, LayoutStyle(flow: .row, gap: 5))
        var first = fixed(100, 20)
        first.minWidth = .points(84)
        first.maxWidth = .points(112)
        first.shrink = 1
        first.grow = 1
        let a = add(root, first)
        var sibling = fixed(50, 20)
        sibling.shrink = 1
        sibling.grow = 1
        let b = add(root, sibling)
        let c = add(root, sibling)
        LayoutSolver.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 170)))
        #expect(a.layoutResult?.frame.size.width == 84)
        #expect(b.layoutResult?.frame.size.width == 38)
        #expect(c.layoutResult?.frame.x == 132)
        LayoutSolver.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 260)))
        #expect(a.layoutResult?.frame.size.width == 112)
        #expect(b.layoutResult?.frame.size.width == 69)
        first.minWidth = .auto
        a.layoutStyle = first
        LayoutSolver.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 170)))
        #expect(a.layoutResult?.frame.size.width == 80)
        #expect(b.layoutResult?.frame.size.width == 40)
    }

    @Test func opposingFlexBoundsCanReleaseTheSmallerViolation() {
        let root = add(nil, LayoutStyle(flow: .row))
        var child = fixed(20, 10)
        child.grow = 1
        var lower = child
        lower.minWidth = .points(45)
        var upper = child
        upper.maxWidth = .points(32)
        let a = add(root, lower)
        let b = add(root, upper)
        let c = add(root, child)
        // Both limits bind at one third of 100. After the minimum freezes,
        // neither remaining child reaches the maximum.
        LayoutSolver.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 100)))
        #expect(a.layoutResult?.frame.size.width == 45)
        #expect(b.layoutResult?.frame.size.width == 27.5)
        #expect(c.layoutResult?.frame.x == 72.5)
        LayoutSolver.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 160)))
        #expect(a.layoutResult?.frame.size.width == 64)
        #expect(b.layoutResult?.frame.size.width == 32)
        #expect(c.layoutResult?.frame.size.width == 64)
    }

    @Test func intrinsicFlexBasisOverridesPreferredMainSize() {
        let root = add(nil, LayoutStyle(flow: .row))
        var style = fixed(100, 16)
        style.basis = .minContent
        // A view receives the minimum constraint for a min-content probe.
        style.minWidth = .points(24)
        let child = TextProbe()
        child.preferredWidth = 76
        add(root, style, child)
        LayoutSolver.layout(root)
        #expect(child.layoutResult?.frame.size.width == 24)
        style.basis = .maxContent
        child.layoutStyle = style
        LayoutSolver.layout(root)
        #expect(child.layoutResult?.frame.size.width == 76)
    }

    @Test(arguments: [LayoutFlow.row, .column])
    func reflowFromAnInteriorEditMatchesFreshLines(flow: LayoutFlow) {
        let row = flow == .row
        var style = fixed(100, 100)
        style.flow = flow
        style.wrap = .wrap
        func item(_ main: Double, _ cross: Double) -> LayoutStyle {
            row ? fixed(main, cross) : fixed(cross, main)
        }
        let root = add(nil, style)
        let children = (0..<16).map { _ in add(root, item(30, 10)) }
        LayoutSolver.layout(root)
        func check(_ index: Int, _ main: Double, _ cross: Double) {
            let previous = children.map(\.layoutResult)
            children[index].layoutStyle = item(main, cross)
            let fresh = add(nil, style)
            let expected = children.map { add(fresh, $0.layoutStyle) }
            LayoutSolver.layout(fresh)
            var changes: [ViewID] = []
            LayoutSolver.layout(root).forEach { view, _, _ in
                if view !== root { changes.append(view.id) }
            }
            let ids = children.indices.filter { expected[$0].layoutResult != previous[$0] }
            #expect(changes == ids.map { children[$0].id })
            #expect(root.layoutResult == fresh.layoutResult)
            #expect(children.map(\.layoutResult) == expected.map(\.layoutResult))
        }
        check(6, 8, 10)
        check(6, 30, 10)
        check(8, 28, 22)
        check(8, 30, 10)
        check(9, 0, 0)
        check(10, 35, 15)
        check(15, 29, 10)
        children[10].invalidateIntrinsicContentSize()
        check(10, 35, 15)
    }

    @Test func wrappingUsesFinalWidthsAndBothBaselines() {
        var style = LayoutStyle(flow: .row, width: .points(90))
        style.alignItems = .lastBaseline
        let root = add(nil, style)
        var leaf = LayoutStyle()
        leaf.shrink = 1
        let a = TextProbe()
        a.preferredWidth = 100
        add(root, leaf, a)
        let b = TextProbe()
        b.preferredWidth = 30
        b.lineHeight = 20
        b.first = 12
        b.descent = 8
        add(root, fixed(30, 20), b)
        LayoutSolver.layout(root)
        #expect(a.widths == [100, 60])
        #expect(a.layoutResult?.frame.size.height == 32)
        #expect(b.layoutResult?.frame.y == 14)
        #expect(root.layoutResult?.frame.size.height == 34)
        style.alignItems = .firstBaseline
        root.layoutStyle = style
        LayoutSolver.layout(root)
        #expect(a.layoutResult?.frame.y == 2)
        #expect(b.layoutResult?.frame.y == 0)
        #expect(a.widths == [100, 60])
    }

    @Test func reverseWrapStretchDistributionAndVisibility() {
        var style = LayoutStyle(flow: .row, width: .points(100), height: .points(84), gap: 4)
        style.reverse = true
        style.wrap = .wrapReverse
        style.justifyContent = .spaceBetween
        style.alignContent = .stretch
        style.alignItems = .stretch
        let root = add(nil, style)
        var item = LayoutStyle(width: .points(40))
        let first = add(root, item)
        item.visibility = .hidden
        let second = add(root, item)
        let last = add(root, LayoutStyle(width: .points(40)))
        let rtl = LayoutProposal(direction: .rightToLeft)
        LayoutSolver.layout(root, proposal: rtl)
        #expect(first.layoutResult?.frame.x == 0)
        #expect(first.layoutResult?.frame.y == 44)
        #expect(second.layoutResult?.frame.x == 60)
        #expect(second.layoutResult?.visibility == .hidden)
        #expect(last.layoutResult?.frame.y == 0)
        #expect(last.layoutResult?.frame.size.height == 40)
        item.visibility = .excluded
        second.layoutStyle = item
        LayoutSolver.layout(root)
        #expect(first.layoutResult?.frame.x == 60)
        #expect(last.layoutResult?.frame.x == 0)
        #expect(last.layoutResult?.frame.size.height == 84)
        #expect(second.layoutResult?.frame.size == LayoutSize())
    }

    @Test func staticAncestorsForwardThePaddingBoxAndClipOverflow() {
        var style = fixed(120, 80)
        style.border = LayoutInsets(top: 2, right: 4, bottom: 2, left: 4)
        style.padding = LayoutInsets(top: 6, left: 8)
        let root = add(nil, style)
        var middle = fixed(50, 20)
        middle.position = .static
        middle.margin = LayoutInsets(top: 2, left: 3)
        let box = add(root, middle)
        var floating = LayoutStyle(height: .points(12))
        floating.position = .absolute
        floating.offsets = LayoutOffsets(
            right: .points(-10), bottom: .points(0), left: .percent(0.25))
        let label = add(box, floating)
        LayoutSolver.layout(root)
        #expect(root.layoutResult?.contentInsets.left == 12)
        #expect(box.layoutResult?.frame.x == 15)
        #expect(label.layoutResult?.frame.x == 17)
        #expect(label.layoutResult?.frame.y == 56)
        #expect(label.layoutResult?.frame.size.width == 94)
        #expect(root.layoutResult?.overflow.right == 6)
        middle.overflow = .scroll
        middle.margin = LayoutInsets(top: 12, left: 9)
        box.layoutStyle = middle
        LayoutSolver.layout(root)
        #expect(label.layoutResult?.frame.x == 11)
        #expect(label.layoutResult?.frame.y == 46)
        #expect(box.layoutResult?.overflow.right == 55)
        #expect(root.layoutResult?.overflow.right == 0)
        middle.position = .relative
        middle.offsets.left = .points(5)
        box.layoutStyle = middle
        LayoutSolver.layout(root)
        #expect(box.layoutResult?.frame.x == 26)
        #expect(label.layoutResult?.frame.x == 12.5)
        #expect(label.layoutResult?.frame.y == 8)
    }

    @Test func gridPlacementSpansFractionalTracksAndConstrainedRows() {
        var style = LayoutStyle(width: .points(203), gap: 3)
        style.grid = LayoutGrid(
            columns: [.bounded(minimum: 10, maximum: 40), .fraction(1), .fraction(2)],
            rows: [.auto], autoRow: .fixed(13))
        let root = add(nil, style)
        let left = add(root, fixed(61, 11))
        var span = LayoutStyle(flow: .row)
        span.gridColumn = LayoutPlacement(start: 1, span: 2)
        span.gridRow = LayoutPlacement(start: 0)
        let group = add(root, span)
        var text = LayoutStyle()
        text.shrink = 1
        let label = TextProbe()
        label.preferredWidth = 230
        label.lineHeight = 18
        label.wrappedHeight = 36
        add(group, text, label)
        let next = add(root, LayoutStyle())
        let fraction = add(root, LayoutStyle())
        LayoutSolver.layout(root)
        #expect(left.layoutResult?.frame.x == 0)
        #expect(group.layoutResult?.frame.x == 43)
        #expect(label.layoutResult?.frame.size == LayoutSize(width: 160, height: 36))
        #expect(next.layoutResult?.frame.y == 39)
        #expect(root.layoutResult?.frame.size.height == 52)
        let w = fraction.layoutResult!.frame.size.width
        #expect(abs(w - 157.0 / 3) < 1e-10)
        LayoutSolver.layout(root, proposal: LayoutProposal(direction: .rightToLeft))
        #expect(group.layoutResult?.frame.x == 0)
    }

    @Test func gridResizesAfterChangingIntrinsicWidthsAndCellPlacement() {
        func make(_ width: Double, _ span: Int) -> [View] {
            var style = LayoutStyle()
            style.grid = LayoutGrid(columns: [.maxContent, .fraction(1), .fraction(2)])
            style.alignItems = .firstBaseline
            let root = add(nil, style)
            let left = TextProbe()
            left.preferredWidth = width
            add(root, LayoutStyle(), left)
            var cell = LayoutStyle()
            cell.gridColumn = LayoutPlacement(span: span)
            let label = TextProbe()
            label.preferredWidth = 125
            add(root, cell, label)
            return [root, left, label, add(root, fixed(30, 16))]
        }
        let live = make(45, 2)
        for (index, width) in [190.0, 140, 200, 170, 200, 300, 160].enumerated() {
            let intrinsic = index < 2 ? 45.0 : 85.0
            let span = index < 4 ? 2 : 1
            if index == 2 {
                (live[1] as! TextProbe).preferredWidth = intrinsic
                live[1].invalidateIntrinsicContentSize()
            }
            if index == 4 { live[2].layoutStyle.gridColumn = LayoutPlacement(span: span) }
            let fresh = make(intrinsic, span)
            let offer = LayoutProposal(
                width: LayoutAxis(definite: width),
                direction: index == 6 ? .rightToLeft : .leftToRight)
            LayoutSolver.layout(live[0], proposal: offer)
            LayoutSolver.layout(fresh[0], proposal: offer)
            #expect(live.map(\.layoutResult) == fresh.map(\.layoutResult))
        }
    }

    @Test func automaticGridWrapsSpansAndReservesCellsAcrossRows() {
        var style = LayoutStyle(gap: 2)
        style.grid = LayoutGrid(columns: [.fixed(10), .fixed(10), .fixed(10)], autoRow: .fixed(8))
        let root = add(nil, style)
        var two = LayoutStyle()
        two.gridColumn = LayoutPlacement(span: 2)
        let first = add(root, two)
        let second = add(root, two)
        let third = add(root, LayoutStyle())
        LayoutSolver.layout(root)
        #expect(first.layoutResult?.frame.size.width == 22)
        #expect(second.layoutResult?.frame.y == 10)
        #expect(third.layoutResult?.frame.x == 24)
        #expect(third.layoutResult?.frame.y == 10)

        two.gridRow = LayoutPlacement(span: 2)
        first.layoutStyle = two
        LayoutSolver.layout(root)
        #expect(second.layoutResult?.frame.y == 20)
        #expect(third.layoutResult?.frame.y == 20)
        first.removeFromSuperview()
        LayoutSolver.layout(root)
        #expect(second.layoutResult?.frame.y == 0)
        #expect(third.layoutResult?.frame.y == 0)
    }

    @Test func gridFindsGapsAcrossOverlappingSpansAndWordBoundaries() {
        var style = LayoutStyle()
        style.grid = LayoutGrid(
            columns: Array(repeating: .fixed(1), count: 134), autoRow: .fixed(1))
        let root = add(nil, style)
        var pair = LayoutStyle()
        pair.gridColumn = LayoutPlacement(span: 2)
        pair.gridRow = LayoutPlacement(start: 0)
        let wide = add(root, pair)
        let single = add(root, LayoutStyle())
        // Explicit areas reserve both rows even when they follow automatic
        // children in source order. Only column 63 is free before column 131.
        for range in [0..<63, 64..<129, 127..<131] {
            var area = LayoutStyle()
            area.gridColumn = LayoutPlacement(start: range.lowerBound, span: range.count)
            area.gridRow = LayoutPlacement(start: 0, span: 2)
            _ = add(root, area)
        }
        var locked = LayoutStyle()
        locked.gridColumn = LayoutPlacement(start: 128)
        let below = add(root, locked)
        LayoutSolver.layout(root)
        #expect(wide.layoutResult?.frame.x == 131)
        #expect(single.layoutResult?.frame.x == 63)
        #expect(below.layoutResult?.frame.y == 2)
    }

    @Test func mixedGridSkipsFullRowsAtTheTrackLimit() {
        var style = LayoutStyle()
        style.grid = LayoutGrid(autoColumn: .fixed(1), autoRow: .fixed(1))
        let root = add(nil, style)
        var area = LayoutStyle()
        area.gridColumn = LayoutPlacement(start: 0, span: LayoutGrid.limit)
        area.gridRow = LayoutPlacement(start: 0, span: LayoutGrid.limit - 1)
        _ = add(root, area)
        let last = add(root, LayoutStyle())
        LayoutSolver.layout(root)
        #expect(last.layoutResult?.frame.x == 0)
        #expect(last.layoutResult?.frame.y == Double(LayoutGrid.limit - 1))
    }

    @Test func percentageHeightLimitsUseResolvedGridAreaWithoutStretch() {
        var style = LayoutStyle()
        style.grid = LayoutGrid(columns: [.fixed(40), .fixed(40)], rows: [.fixed(80)])
        let root = add(nil, style)
        var short = fixed(10, 10)
        short.minHeight = .percent(0.5)
        var tall = fixed(10, 90)
        tall.maxHeight = .percent(0.75)
        let a = add(root, short)
        let b = add(root, tall)
        LayoutSolver.layout(root)
        #expect(a.layoutResult?.frame.size.height == 40)
        #expect(b.layoutResult?.frame.size.height == 60)
    }

    @Test func anEditInsideAnExcludedSubtreeAppliesWhenItReturns() {
        var style = LayoutStyle(flow: .row)
        let root = add(nil, style)
        let group = add(root, style)
        let inner = add(group, style)
        let leaf = add(inner, LayoutStyle(width: .points(47), height: .points(10)))
        LayoutSolver.layout(root)
        #expect(group.layoutResult?.frame.size.width == 47)
        leaf.layoutStyle.width = .points(20)
        style.visibility = .excluded
        group.layoutStyle = style
        LayoutSolver.layout(root)
        style.visibility = .visible
        group.layoutStyle = style
        LayoutSolver.layout(root)
        #expect(leaf.layoutResult?.frame.size.width == 20)
        #expect(inner.layoutResult?.frame.size.width == 20)
        #expect(group.layoutResult?.frame.size.width == 20)
    }

    @Test func intrinsicQueriesIndefinitePercentagesAndBoundedImplicitPlacement() {
        let root = add(nil, LayoutStyle(flow: .row))
        var child = LayoutStyle(width: .percent(0.5))
        child.minWidth = .points(24)
        let leaf = TextProbe()
        leaf.preferredWidth = 96
        add(root, child, leaf)
        #expect(LayoutSolver.measure(root).size.width == 96)
        child.width = .minContent
        leaf.layoutStyle = child
        #expect(LayoutSolver.measure(root).size.width == 24)
        child.width = .maxContent
        leaf.layoutStyle = child
        #expect(LayoutSolver.measure(root).size.width == 96)
        var grid = LayoutStyle()
        grid.grid = LayoutGrid(autoColumn: .fixed(2), autoRow: .fixed(3))
        root.layoutStyle = grid
        child.minWidth = .auto
        child.width = .points(10)
        child.aspectRatio = 2
        child.gridColumn = LayoutPlacement(start: Int.max, span: Int.max)
        child.gridRow = LayoutPlacement(start: Int.max, span: Int.min)
        leaf.layoutStyle = child
        LayoutSolver.layout(root)
        #expect(leaf.layoutResult?.frame.size.height == 5)
        #expect(leaf.layoutResult?.frame.x == 2046)
        #expect(leaf.layoutResult?.frame.y == 3069)
    }
}
