import UITestSupport
import Testing

@testable import LinuxAccessibility
@testable import BitmeadowUI

@MainActor
private final class RecordingAtSPIExport {
    private(set) var model: AtSPIExportModel
    private(set) var updates: [AtSPIExportUpdate] = []

    init(applicationName: String = "Bitmeadow") {
        model = AtSPIExportModel(applicationName: applicationName)
    }

    func bridge(scene: WindowScene) -> AtSPIBridge {
        AtSPIBridge(scene: scene) { [self] update in
            updates.append(model.apply(update: update))
        }
    }
}

@MainActor
@Suite(.uiContext)
struct AtSPIExportModelTests {
    private func makeScene(root: View) -> WindowScene {
        root.frame = Rect(x: 0, y: 0, width: 200, height: 100)
        let window = Window(
            title: "Preferences",
            frame: Rect(x: 40, y: 30, width: 200, height: 100))
        window.setContentView(root)
        window.orderFront()
        return WindowScene(inMemoryWindows: [window])
    }

    @Test func oneServiceRoutesMultipleScenesAndRetiresTheLastRoot() {
        let first = Button(title: "First")
        let second = Button(title: "Second")
        let a = makeScene(root: first)
        let b = makeScene(root: second)
        let service = AtSPIService(applicationName: "Test")
        defer { service.close() }
        let bridge = AtSPIBridge(scene: a, service: service)
        _ = b.accessibilityTree.publish()
        bridge.attach(b)
        bridge.attach(b)
        var presses = 0
        second.onPress { _ in presses += 1 }
        let roots = bridge.publish().rootIDs
        #expect(roots.count == 2)
        #expect(bridge.perform(.init(target: second.accessibilityID, action: .press)))
        #expect(presses == 1)
        bridge.detach(a)
        #expect(service.model.object(for: first.accessibilityID) == nil)
        #expect(service.model.object(for: second.accessibilityID) != nil)
        let replacement = makeScene(root: Button(title: "First"))
        bridge.attach(replacement)
        #expect(bridge.publish().rootIDs.count == 2)
        #expect(!bridge.perform(.init(target: first.accessibilityID, action: .press)))
        bridge.detach(b)
        bridge.detach(replacement)
        #expect(service.model.objects[AtSPIExportModel.rootPath]?.childPaths == [])
        #expect(service.model.object(for: second.accessibilityID) == nil)
        #expect(!bridge.perform(.init(target: second.accessibilityID, action: .press)))
    }

    @Test func unchangedApplicationSkipsExportButReorderAndSpeechReachIt() throws {
        let label = Label("Hello")
        let scene = makeScene(root: label)
        let first = try #require(scene.windows.first)
        let second = Window(title: "Other")
        scene.orderFront(second)
        scene.accessibilityTree.publish()
        let recorder = RecordingAtSPIExport()
        let bridge = recorder.bridge(scene: scene)
        let initial = bridge.publish()
        #expect(initial.inserted.contains { $0.id == label.accessibilityID })
        #expect(bridge.publish().revision == initial.revision)
        #expect(recorder.updates.count == 1)
        scene.orderFront(first)
        let reordered = bridge.publish()
        #expect(reordered.revision == initial.revision + 1)
        #expect(
            recorder.model.objects[AtSPIExportModel.rootPath]?.childPaths
                == [second, first].map { AtSPIExportModel.path(for: $0.accessibilityID) })
        label.postAccessibilityAnnouncement("Ready")
        #expect(bridge.publish().notifications.count == 1)
        #expect(recorder.updates.count == 3)
        bridge.detach(scene)
        #expect(recorder.model.objects.count == 1)
        #expect(bridge.publish().isEmpty)
        #expect(recorder.updates.count == 4)
    }

    @Test func anUpdateProjectsOnlyTheObjectsItNames() {
        let root = View()
        let buttons = (0..<64).map { Button(title: "Item \($0)") }
        for button in buttons { root.addSubview(button) }
        let scene = makeScene(root: root)
        defer { withExtendedLifetime(scene) {} }
        let tree = scene.accessibilityTree
        var model = AtSPIExportModel(applicationName: "Test")

        let update = tree.publish()
        let initial = model.project(update: update)
        #expect(tree.snapshot.nodes.count > buttons.count)
        #expect(initial.objectsProjected == UInt64(tree.snapshot.nodes.count + 1))
        #expect(initial.addedPaths == initial.objectsProjected)

        let unchanged = tree.publish()
        let clean = model.project(update: unchanged)
        #expect(clean.objectsProjected == 0)
        #expect(clean.emittedEvents == 0)

        buttons[7].title = "Renamed"
        let renamed = tree.publish()
        let incremental = model.project(update: renamed)
        #expect(incremental.objectsProjected == 1)
        #expect(incremental.objectsReused == initial.exportedObjects - 1)
        #expect(incremental.emittedEvents == 1)
        #expect(incremental.addedPaths == 0)
        #expect(incremental.removedPaths == 0)
    }

    @Test func onlyAChangeInACollectionsSizeReportsItsChildren() throws {
        let list = ListView()
        list.frame = Rect(x: 0, y: 0, width: 200, height: 84)
        list.makeRow = { View() }
        list.applySnapshot(try CollectionSnapshot(ids: Array(0..<100)))
        list.layoutIfNeeded()
        let scene = makeScene(root: list)
        defer { withExtendedLifetime(scene) {} }
        let tree = scene.accessibilityTree
        var model = AtSPIExportModel(applicationName: "Test")
        func childEvents() -> Int {
            let update = tree.publish()
            return model.apply(update: update).events.count {
                $0.kind == .childrenAdded || $0.kind == .childrenRemoved
            }
        }
        _ = childEvents()

        list.contentOffset = Point(x: 0, y: 1_000)
        #expect(childEvents() == 0)
        let states = try #require(model.object(for: list.accessibilityID)?.states)
        #expect(states[0] & (1 << 31) != 0)

        list.applySnapshot(try CollectionSnapshot(ids: Array(0..<2)))
        #expect(childEvents() > 0)
    }

    @Test func stablePathsRolesStatesAndActionsSurviveUpdates() throws {
        let root = View()
        let button = Button(title: "Apply")
        button.frame = Rect(x: 10, y: 12, width: 80, height: 30)
        root.addSubview(button)
        let scene = makeScene(root: root)
        let adapter = RecordingAtSPIExport(applicationName: "Settings")
        let bridge = adapter.bridge(scene: scene)
        var presses = 0
        button.onPress { _ in presses += 1 }

        _ = bridge.publish()
        let object = try #require(
            adapter.model.object(
                for: button.accessibilityID))
        #expect(
            object.path
                == AtSPIExportModel.path(
                    for: button.accessibilityID))
        #expect(object.role == 43)
        // AT-SPI enabled, sensitive, showing and visible.
        let expected: UInt32 = (1 << 8) | (1 << 24) | (1 << 25) | (1 << 30)
        #expect(object.states[0] & expected == expected)
        #expect(object.name == "Apply")
        #expect(
            object.frame
                == Rect(
                    x: 50, y: 42, width: 80, height: 30))
        #expect(object.interfaces.contains(AtSPIInterface.action))
        #expect(object.actions.first == .press)
        #expect(
            bridge.perform(
                .init(
                    target: button.accessibilityID,
                    action: .press)))
        #expect(presses == 1)

        button.frame.origin.x = 20
        _ = bridge.publish()
        let moved = try #require(
            adapter.model.object(
                for: button.accessibilityID))
        #expect(moved.path == object.path)
        #expect(
            adapter.updates.last?.events.contains {
                $0.kind == .boundsChanged && $0.sourcePath == object.path
            } == true)
    }

    @Test func plainTextAdvertisesSelectableTextInTheHighStateWord() throws {
        let field = TextField(string: "public")
        let scene = makeScene(root: field)
        let adapter = RecordingAtSPIExport()
        let bridge = adapter.bridge(scene: scene)
        _ = bridge.publish()
        let object = try #require(adapter.model.object(for: field.accessibilityID))
        #expect(object.states[1] & (1 << (38 - 32)) != 0)
    }

    @Test func secureTextNeverAdvertisesTextOrEditableText() throws {
        let field = TextField(string: "secret", isSecure: true)
        let scene = makeScene(root: field)
        let adapter = RecordingAtSPIExport()
        let bridge = adapter.bridge(scene: scene)

        _ = bridge.publish()
        let object = try #require(
            adapter.model.object(
                for: field.accessibilityID))
        #expect(object.role == 40)
        #expect(object.states[1] & (1 << (38 - 32)) == 0)
        #expect(object.text.isEmpty)
        #expect(object.valueText.isEmpty)
        #expect(!object.interfaces.contains(AtSPIInterface.text))
        #expect(!object.interfaces.contains(AtSPIInterface.editableText))
        #expect(!object.actions.contains(.setText))
    }

    @Test func removalEmitsConcreteChildAndWindowEvents() throws {
        let button = Button(title: "Remove")
        let scene = makeScene(root: button)
        let adapter = RecordingAtSPIExport()
        let bridge = adapter.bridge(scene: scene)
        _ = bridge.publish()
        let path = AtSPIExportModel.path(for: button.accessibilityID)

        button.isHidden = true
        _ = bridge.publish()

        #expect(adapter.model.objects[path] == nil)
        #expect(adapter.updates.last?.removedPaths.contains(path) == true)
        #expect(
            adapter.updates.last?.events.contains {
                $0.kind == .childrenRemoved && $0.relatedPath == path
            } == true)
    }

    @Test func neutralNotificationsMapToATSPIFocusValueSelectionAndAnnouncement()
        throws
    {
        let root = View()
        let button = Button(title: "Focus")
        let slider = Slider()
        let tabs = SegmentedControl(segments: [
            SegmentOption(id: "one", title: "One"),
            SegmentOption(id: "two", title: "Two"),
        ])
        root.addSubview(button)
        root.addSubview(slider)
        root.addSubview(tabs)
        let scene = makeScene(root: root)
        let adapter = RecordingAtSPIExport()
        let bridge = adapter.bridge(scene: scene)
        _ = bridge.publish()

        #expect(button.window?.makeFirstResponder(button) == true)
        slider.value = 0.5
        tabs.setSelectedIDs([CollectionItemID("two")])
        button.postAccessibilityAnnouncement("Saved", priority: .assertive)
        let update = bridge.publish()

        #expect(update.notifications.contains { $0.kind == .focus })
        let events = try #require(adapter.updates.last?.events)
        #expect(events.contains { $0.kind == .focus })
        #expect(events.contains { $0.kind == .valueChanged })
        #expect(events.contains { $0.kind == .selectionChanged })
        #expect(
            events.contains {
                $0.kind == .announcement && $0.text == "Saved"
            })
    }

    @Test func propertyStateAndTextDiffsProduceEventsWithoutSecureText()
        throws
    {
        let root = View()
        let button = Button(title: "Before")
        let field = TextField(string: "before")
        let secure = TextField(string: "secret-before", isSecure: true)
        root.addSubview(button)
        root.addSubview(field)
        root.addSubview(secure)
        let scene = makeScene(root: root)
        let adapter = RecordingAtSPIExport()
        let bridge = adapter.bridge(scene: scene)
        _ = bridge.publish()

        button.title = "After"
        button.isEnabled = false
        field.stringValue = "after"
        secure.stringValue = "secret-after"
        _ = bridge.publish()

        let events = try #require(adapter.updates.last?.events)
        #expect(
            events.contains {
                $0.kind == .propertyChanged
                    && $0.sourcePath
                        == AtSPIExportModel.path(
                            for: button.accessibilityID)
                    && $0.text == "After"
            })
        #expect(
            events.contains {
                $0.kind == .stateChanged
                    && $0.sourcePath
                        == AtSPIExportModel.path(
                            for: button.accessibilityID)
            })
        #expect(
            events.contains {
                $0.kind == .textChanged
                    && $0.sourcePath
                        == AtSPIExportModel.path(
                            for: field.accessibilityID)
                    && $0.text == "after"
            })
        #expect(
            !events.contains {
                $0.text?.contains("secret") == true
            })
    }
}
