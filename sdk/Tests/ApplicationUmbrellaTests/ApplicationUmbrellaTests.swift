import Bitmeadow
import Observation
import Testing

@MainActor
private struct PortableUmbrellaFixtureApp: App {
    var body: some Scene {
        EmptyScene()
    }
}

@MainActor
@Test func portableUmbrellaHasOneUnambiguousApplicationVocabulary() {
    _ = PortableUmbrellaFixtureApp().body
    let frame = Rect(x: 2, y: 3, width: 5, height: 7)
    let color = Color(0.1, 0.2, 0.3, 1)

    #expect(frame.origin == Point(x: 2, y: 3))
    #expect(frame.size == Size(width: 5, height: 7))
    #expect(color.a == 1)
}

@MainActor
private struct WindowedUmbrellaFixtureApp: App {
    var body: some Scene {
        WindowGroup("Fixture") { View() }
    }
}

/// `App.main()` comes from the umbrella. An installed host always wins over the
/// platform default, so tests and tools present through their own host.
@MainActor
@Test func mainPresentsThroughTheInstalledHost() {
    let host = InMemoryAppHost()
    defer { host.detach() }
    BitmeadowAppRuntime.installHost(host)

    WindowedUmbrellaFixtureApp.main()

    #expect(host.presentedScenes.count == 1)
    #expect(host.presentedScenes.first?.request.title == "Fixture")
}

@MainActor
@Test func manuallyPlacedLabelsCanChangeWithoutAParentLayoutPass() throws {
    let host = InMemoryAppHost()
    defer { host.detach() }
    BitmeadowAppRuntime.installHost(host)
    WindowedUmbrellaFixtureApp.main()
    let scene = try #require(host.presentedScenes.first?.scene)
    scene.uiContext.construct {
        let parent = View()
        let label = Label("A")
        parent.addSubview(label)
        parent.setIntrinsicSizeDependency(on: label, enabled: false)
        parent.layoutIfNeeded()
        label.text = "B"
        #expect(!parent.needsLayout && !label.needsLayout)
        parent.setIntrinsicSizeDependency(on: label, enabled: true)
        #expect(parent.needsLayout)
    }
}

@MainActor
@Observable
private final class SwitchModel {
    var selected = false
}

private final class SwitchControl: Control, ViewPropertyUpdating {
    let model = SwitchModel()
    var painted: [Bool] = []

    func updateProperties() { isSelected = model.selected }

    override func draw(in context: GraphicsContext) { painted.append(isSelected) }
}

@MainActor
@Test func modelUpdatesDrivePaintThroughControlState() throws {
    let host = InMemoryAppHost()
    defer { host.detach() }
    BitmeadowAppRuntime.installHost(host)
    WindowedUmbrellaFixtureApp.main()
    let scene = try #require(host.presentedScenes.first?.scene)
    let control = scene.uiContext.construct { SwitchControl() }
    control.frame = Rect(width: 48, height: 32)
    control.updatePropertiesIfNeeded()
    control.displayIfNeeded()
    control.model.selected = true
    control.updatePropertiesIfNeeded()
    control.displayIfNeeded()
    control.model.selected = false
    control.model.selected = true
    control.updatePropertiesIfNeeded()
    control.displayIfNeeded()
    #expect(control.painted == [false, true])
}
