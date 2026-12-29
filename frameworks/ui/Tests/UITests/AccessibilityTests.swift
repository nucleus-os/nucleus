import UITestSupport
import Testing

@testable import NucleusUI

@MainActor
@Suite(.uiContext) struct AccessibilityTests {
    @Test func viewAccessibilityDefaultsAreEnumerable() throws {
        let view = View()

        #expect(!view.isAccessibilityElement)
        #expect(view.accessibilityLabel == nil)
        #expect(view.accessibilityHint == nil)
        #expect(view.accessibilityValue == nil)
        #expect(view.accessibilityRole == nil)
        #expect(view.accessibilityTraits == [])
        #expect(view.accessibilityChildren == nil)
        #expect(view.accessibilityProperties == AccessibilityProperties())
    }

    @Test func clearingAccessibilityCapabilitiesKeepsOtherValues() {
        let parent = View()
        parent.clearAccessibilityAction(.press)
        parent.accessibilityLabel = "Group"
        for _ in 0..<2 {
            weak var survivor: View?
            do {
                let child = View()
                survivor = child
                parent.accessibilityChildren = [child]
                parent.accessibilityVirtualChildrenProvider = { [child] in
                    _ = child.id
                    return []
                }
                parent.setAccessibilityAction(.press) { [child] _ in child.isHidden }
            }
            parent.accessibilityChildren = nil
            parent.accessibilityVirtualChildrenProvider = nil
            #expect(survivor != nil)
            parent.clearAccessibilityAction(.press)
            #expect(survivor == nil)
            #expect(parent.accessibilityLabel == "Group")
        }
    }

    @Test func viewAccessibilityIndividualSettersUpdateProperties() throws {
        let view = View()

        view.isAccessibilityElement = true
        view.accessibilityLabel = "Continue"
        view.accessibilityHint = "Moves to the next page"
        view.accessibilityValue = "Ready"
        view.accessibilityRole = .button
        view.accessibilityTraits = [.button, .selected]

        #expect(
            view.accessibilityProperties
                == AccessibilityProperties(
                    isElement: true,
                    label: "Continue",
                    hint: "Moves to the next page",
                    value: "Ready",
                    role: .button,
                    traits: [.button, .selected]
                ))
    }

    @Test func viewAccessibilityBatchSetterUpdatesIndividualAccessors() throws {
        let view = View()

        view.accessibilityProperties = AccessibilityProperties(
            isElement: true,
            label: "Preview",
            hint: "Shows the selected image",
            value: "Image 3 of 5",
            role: .image,
            traits: [.image, .updatesFrequently]
        )

        #expect(view.isAccessibilityElement)
        #expect(view.accessibilityLabel == "Preview")
        #expect(view.accessibilityHint == "Shows the selected image")
        #expect(view.accessibilityValue == "Image 3 of 5")
        #expect(view.accessibilityRole == .image)
        #expect(view.accessibilityTraits == [.image, .updatesFrequently])
    }

    @Test func accessibilityChildrenAreExplicitAndNotInherited() throws {
        let parent = View()
        let child = View()

        parent.addSubview(child)
        parent.accessibilityChildren = [child]

        #expect(parent.accessibilityChildren?.count == 1)
        #expect(child.accessibilityChildren == nil)
        #expect(child.accessibilityProperties == AccessibilityProperties())
    }

    @Test func buttonUsesBaseAccessibilitySurface() throws {
        let button = Button(title: "Install")

        button.accessibilityProperties = AccessibilityProperties(
            isElement: true,
            label: "Install",
            role: .button,
            traits: [.button]
        )

        #expect(button.isAccessibilityElement)
        #expect(button.accessibilityLabel == "Install")
        #expect(button.accessibilityRole == .button)
        #expect(button.accessibilityTraits == [.button])
    }

    private func makeScene(
        root: View,
        frame: Rect = Rect(x: 100, y: 50, width: 300, height: 200)
    ) -> (WindowScene, Window) {
        let window = Window(title: "Accessible", frame: frame)
        window.setContentView(root)
        window.orderFront()
        return (WindowScene(inMemoryWindows: [window]), window)
    }

    @Test func arrangedOrderAndFocusSurviveResizingAndReordering() throws {
        final class InputObserver: TextInputAdapter {
            var origins: [Double] = []
            func textInputDidActivate(_ client: any TextInputClient) {}
            func textInputDidDeactivate(_ client: any TextInputClient) {}
            func textInputDidChangeState(
                _ client: any TextInputClient, cause: TextInputChangeCause
            ) {
                if let field = client as? TextField { origins.append(field.frame.origin.x) }
            }
        }
        let root = View(flow: .row, sizing: .equal)
        root.isAccessibilityElement = true
        let field = TextField()
        let button = Button(title: "Apply")
        root.setArrangedBody { [field, button] }
        let (scene, window) = makeScene(root: root)
        let input = InputObserver()
        window.installTextInputAdapter(input)
        scene.makeKey(window)
        try #require(window.makeFirstResponder(field))
        let tree = scene.accessibilityTree
        root.layoutIfNeeded()
        tree.publish()
        #expect(
            tree.snapshot.nodes[root.accessibilityID]?.childIDs == [
                field.accessibilityID, button.accessibilityID,
            ])
        root.setArrangedBody { [button, field] }
        window.setFrame(Rect(x: 0, y: 0, width: 251.5, height: 32))
        root.layoutIfNeeded()
        let diff = tree.publish()
        #expect(diff.removed.isEmpty && field.isFocused)
        #expect(
            tree.snapshot.nodes[root.accessibilityID]?.childIDs == [
                button.accessibilityID, field.accessibilityID,
            ])
        #expect(tree.snapshot.nodes[field.accessibilityID]?.frameInScene.origin.x == 125.75)
        window.setFrame(Rect(x: 0, y: 0, width: 224, height: 32))
        input.origins = []
        root.layoutIfNeeded()
        #expect(input.origins.contains(112))
        tree.publish()
        #expect(tree.snapshot.nodes[field.accessibilityID]?.frameInScene.origin.x == 112)
        #expect(tree.publish().updated.isEmpty)
    }

    @Test func stackMembershipChangesPreserveAnActiveComposition() throws {
        let stack = View(axis: .horizontal, distribution: .fillEqually)
        stack.isAccessibilityElement = true
        let field = TextField()
        let cancel = Button(title: "Cancel")
        let help = Button(title: "Help")
        let apply = Button(title: "Apply")
        stack.replaceArrangedSubviews(with: [field, cancel, help, apply])
        let (scene, window) = makeScene(root: stack, frame: Rect(width: 400, height: 80))
        scene.makeKey(window)
        try #require(window.makeFirstResponder(field))
        field.setMarkedText("かな", selectedRange: 1..<1)
        stack.layoutIfNeeded()
        let tree = scene.accessibilityTree
        tree.publish()
        let original = field.accessibilityID
        #expect(
            tree.snapshot.nodes[stack.accessibilityID]?.childIDs == [
                original, cancel.accessibilityID, help.accessibilityID, apply.accessibilityID,
            ])

        stack.removeArrangedSubview(cancel)
        help.isHidden = true
        stack.replaceArrangedSubviews(with: [apply, help, field])
        stack.layoutStyle.flow = .column
        stack.layoutIfNeeded()
        let changes = tree.publish()
        #expect(cancel.superview == nil)
        #expect(stack.subviews.map(\.id) == [apply.id, help.id, field.id])
        #expect(stack.arrangedSubviews.map(\.id) == stack.subviews.map(\.id))
        #expect(changes.removed.contains(cancel.accessibilityID))
        #expect(changes.removed.contains(help.accessibilityID))
        #expect(!changes.removed.contains(original))
        let visible = tree.snapshot.nodes[stack.accessibilityID]?.childIDs
        #expect(visible == [apply.accessibilityID, original])
        #expect(apply.frame == Rect(width: 400, height: 40))
        #expect(field.frame == Rect(x: 0, y: 40, width: 400, height: 40))
        #expect(tree.snapshot.nodes[original]?.frameInScene == field.frame)
        #expect(field.isFocused && window.textInputContext.activeClient === field)
        #expect(field.markedRange == 0..<2 && field.selectedRange == 1..<1)
        #expect(field.stringValue == "かな")
    }

    @Test func detachedActionsRequirePublicationOfTheNewAttachment() throws {
        let root = View()
        let button = Button(title: "Install")
        root.addSubview(button)
        let (scene, _) = makeScene(root: root)
        var presses = 0
        button.onPress { _ in presses += 1 }
        let tree = scene.accessibilityTree
        let request = AccessibilityActionRequest(target: button.accessibilityID, action: .press)
        tree.publish()
        button.removeFromSuperview()
        #expect(!tree.perform(request))
        root.addSubview(button)
        #expect(!tree.perform(request))
        tree.publish()
        #expect(tree.perform(request))
        try scene.disconnect()
        #expect(!tree.perform(request))
        #expect(tree.publish().removed.contains(button.accessibilityID))
        #expect(tree.publish().removed.isEmpty)
        #expect(presses == 1)
    }

    @Test func translatedSiblingsKeepSceneFramesThroughNestedScrollingAndReversal() throws {
        let outer = View()
        let row = View(flow: .row)
        row.frame = Rect(x: 20, y: 10, width: 200, height: 32)
        outer.addSubview(row)
        let items = (0..<8).map { _ in View() }
        for child in items {
            child.layoutStyle.width = .points(16)
            child.isAccessibilityElement = true
        }
        row.replaceArrangedSubviews(with: items)
        let (scene, _) = makeScene(root: outer)
        let tree = scene.accessibilityTree
        let target = items[5]
        outer.layoutIfNeeded()
        tree.publish()
        let original = try #require(tree.snapshot.nodes[target.accessibilityID]?.frameInScene)
        outer.boundsOrigin = Point(x: 5, y: 2)
        row.boundsOrigin = Point(x: 3, y: 1)
        for delta in [1.5, 0] {
            items[0].layoutStyle.width = .points(16 + delta)
            outer.layoutIfNeeded()
            let changes = tree.publish()
            #expect(changes.inserted.isEmpty && changes.removed.isEmpty)
            let frame = try #require(tree.snapshot.nodes[target.accessibilityID]?.frameInScene)
            #expect(frame.x == original.x - 8 + delta)
            #expect(frame.y == original.y - 3)
            let point = Point(x: frame.x - 100 + 1 + 5, y: frame.y - 50 + 1 + 2)
            #expect(outer.hitTest(point) === target)
        }
    }

    @Test func treeFramesAndActionsUseStableSemanticIdentity() throws {
        let root = View()
        let button = Button(title: "Install")
        button.frame = Rect(x: 10, y: 20, width: 80, height: 30)
        root.addSubview(button)
        let (scene, _) = makeScene(root: root)
        var presses = 0
        button.onPress { _ in presses += 1 }

        let first = scene.accessibilityTree.publish()
        let node = try #require(
            scene.accessibilityTree.snapshot.nodes[button.accessibilityID])
        #expect(
            node.frameInScene
                == Rect(x: 110, y: 70, width: 80, height: 30))
        #expect(node.label == "Install")
        #expect(node.actions.contains(.press))
        #expect(
            scene.accessibilityTree.perform(
                .init(
                    target: button.accessibilityID,
                    action: .press)))
        #expect(presses == 1)

        let second = scene.accessibilityTree.publish()
        #expect(first.inserted.contains { $0.id == button.accessibilityID })
        #expect(second.inserted.isEmpty)
        #expect(second.removed.isEmpty)
        #expect(scene.accessibilityTree.lastMetrics.nodesVisited == 1)
        #expect(
            scene.accessibilityTree.lastMetrics.cachedSubtreesReused == 1)
    }

    @Test func valueChangesPublishAnIncrementalNodeAndNotification() {
        let slider = Slider()
        slider.frame = Rect(x: 0, y: 0, width: 120, height: 24)
        let (scene, _) = makeScene(root: slider)
        _ = scene.accessibilityTree.publish()

        slider.value = 0.5
        let update = scene.accessibilityTree.publish()
        #expect(update.inserted.isEmpty)
        #expect(update.removed.isEmpty)
        #expect(update.updated.map(\.id) == [slider.accessibilityID])
        #expect(
            update.notifications.contains {
                $0.kind == .value && $0.target == slider.accessibilityID
            })
    }

    @Test func virtualizedOffscreenItemsRemainDiscoverableAndStable()
        throws
    {
        let list = ListView()
        list.frame = Rect(x: 0, y: 0, width: 200, height: 84)
        list.makeRow = { View() }
        list.accessibilityItemProperties = { _, index in
            AccessibilityProperties(
                isElement: true,
                label: "Result \(index)",
                role: .listItem)
        }
        try list.applySnapshot(CollectionSnapshot(ids: Array(0..<100)))
        list.layoutIfNeeded()
        let (scene, _) = makeScene(root: list)
        _ = scene.accessibilityTree.publish()
        let tree = scene.accessibilityTree
        let described = tree.snapshot.nodes.values.filter { $0.role == .listItem }
        #expect(described.count == list.materializedRowCount)
        #expect(list.materializedRowCount < 50)
        #expect(tree.snapshot.nodes[list.accessibilityID]?.itemCount == 100)
        #expect(tree.itemIDs(of: list.accessibilityID).count == 100)
        #expect(tree.itemID(at: 100, of: list.accessibilityID) == nil)

        // An item the snapshot leaves out answers by its identity.
        let fiftyID = try #require(tree.itemID(at: 50, of: list.accessibilityID))
        #expect(tree.snapshot.nodes[fiftyID] == nil)
        let itemFifty = try #require(tree.node(for: fiftyID))
        #expect(itemFifty.label == "Result 50")
        #expect(itemFifty.itemIndex == 50)
        #expect(itemFifty.parentID == list.accessibilityID)

        let reordered = [50] + Array(0..<50) + Array(51..<100)
        try list.applySnapshot(CollectionSnapshot(ids: reordered))
        _ = scene.accessibilityTree.publish()
        // The list holds its place, so the item now lies above the visible rows.
        let movedID = try #require(tree.itemID(at: 0, of: list.accessibilityID))
        let moved = try #require(tree.node(for: movedID))
        #expect(moved.label == "Result 0")
        #expect(moved.id == itemFifty.id)
        #expect(moved.itemIndex == 0)

        // Acting on a distant item focuses it, which brings it into view.
        let last = try #require(tree.itemID(at: 99, of: list.accessibilityID))
        #expect(tree.perform(.init(target: last, action: .select)))
        #expect(tree.selectedItemIDs(of: list.accessibilityID) == [last])
        #expect(tree.perform(.init(target: last, action: .focus)))
        _ = tree.publish()
        #expect(tree.snapshot.nodes[last]?.label == "Result 99")

        // The focused item stays described after it scrolls away.
        list.contentOffset = .zero
        _ = tree.publish()
        #expect(tree.snapshot.nodes[last]?.itemIndex == 99)

        try list.applySnapshot(CollectionSnapshot(ids: Array(0..<10)))
        _ = tree.publish()
        #expect(tree.node(for: last) == nil)
        #expect(!tree.perform(.init(target: last, action: .select)))
    }

    @Test(arguments: [false, true])
    func scrollingACollectionCostsWhatItsViewportShows(grid: Bool) throws {
        func visited(items: Int) throws -> (UInt64, Int) {
            let view: ScrollView
            let snapshot = try CollectionSnapshot(ids: Array(0..<items))
            var described = 0
            let properties: (CollectionItem, Int) -> AccessibilityProperties = { _, index in
                described += 1
                return AccessibilityProperties(isElement: true, label: "Result \(index)")
            }
            if grid {
                let grid = VirtualGridView()
                grid.makeCell = { View() }
                grid.accessibilityItemProperties = properties
                view = grid
            } else {
                let list = ListView()
                list.makeRow = { View() }
                list.accessibilityItemProperties = properties
                view = list
            }
            view.frame = Rect(x: 0, y: 0, width: 200, height: 84)
            (view as? ListView)?.applySnapshot(snapshot)
            (view as? VirtualGridView)?.applySnapshot(snapshot)
            view.layoutIfNeeded()
            let (scene, _) = makeScene(root: view)
            _ = scene.accessibilityTree.publish()
            described = 0
            view.contentOffset = Point(x: 0, y: 1_000)
            _ = scene.accessibilityTree.publish()
            return (scene.accessibilityTree.lastMetrics.nodesVisited, described)
        }
        let small = try visited(items: 1_000)
        let large = try visited(items: 20_000)
        #expect(small == large)
        #expect(large.1 > 0 && large.1 < 100)
    }

    @Test func secureTextIsRedactedFromEveryExportedTextSurface()
        throws
    {
        let field = TextField(string: "hunter2", isSecure: true)
        field.frame = Rect(x: 0, y: 0, width: 180, height: 24)
        let (scene, _) = makeScene(root: field)
        _ = scene.accessibilityTree.publish()
        let node = try #require(
            scene.accessibilityTree.snapshot.nodes[field.accessibilityID])

        #expect(node.value == nil)
        #expect(node.textSelection == nil)
        #expect(node.state.contains(.secure))
        #expect(!node.actions.contains(.setText))
        #expect(!node.actions.contains(.copy))
    }

    @Test func ordinaryTextExportsItsCurrentValue() throws {
        let field = TextField(string: "initial")
        field.frame = Rect(x: 0, y: 0, width: 180, height: 24)
        let (scene, _) = makeScene(root: field)
        _ = scene.accessibilityTree.publish()
        #expect(
            scene.accessibilityTree.snapshot.nodes[
                field.accessibilityID]?.value == "initial")

        field.stringValue = "edited"
        _ = scene.accessibilityTree.publish()
        #expect(
            scene.accessibilityTree.snapshot.nodes[
                field.accessibilityID]?.value == "edited")
    }

    @Test func rangeSliderExportsTwoStableIndependentlyOperableThumbs()
        throws
    {
        let slider = RangeSlider()
        slider.frame = Rect(x: 0, y: 0, width: 120, height: 24)
        slider.lowerValue = 0.2
        slider.upperValue = 0.8
        let (scene, _) = makeScene(root: slider)
        _ = scene.accessibilityTree.publish()
        let children = try #require(
            scene.accessibilityTree.snapshot.nodes[
                slider.accessibilityID]?.childIDs)
        #expect(children.count == 2)
        let lowerID = children[0]
        let lower = try #require(
            scene.accessibilityTree.snapshot.nodes[lowerID])
        #expect(lower.label == "Lower value")
        #expect(lower.role == .slider)
        #expect(lower.state.contains(.focusable))
        #expect(lower.actions.contains(.setValue))

        #expect(
            scene.accessibilityTree.perform(
                .init(
                    target: lowerID,
                    action: .setValue,
                    value: 0.5)))
        #expect(slider.lowerValue == 0.5)
        _ = scene.accessibilityTree.publish()
        #expect(
            scene.accessibilityTree.snapshot.nodes[lowerID]?
                .rangeValue?.current == 0.5)
    }
}
