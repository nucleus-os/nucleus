import NucleusUITestSupport
import Testing

@testable import NucleusLinuxAccessibility
@testable import NucleusUI

@MainActor
private final class RecordingAtSPIExport {
    private(set) var model: AtSPIExportModel
    private(set) var updates: [AtSPIExportUpdate] = []

    init(applicationName: String = "Nucleus") {
        model = AtSPIExportModel(applicationName: applicationName)
    }

    func bridge(scene: WindowScene) -> AtSPIBridge {
        AtSPIBridge(scene: scene) { [self] snapshot, update in
            updates.append(model.apply(snapshot: snapshot, update: update))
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
