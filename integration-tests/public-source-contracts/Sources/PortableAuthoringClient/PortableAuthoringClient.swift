import Nucleus

@MainActor
public func makePortableViewHierarchy() -> View {
    let scene = WindowScene(inMemoryWindows: [])
    return scene.uiContext.construct {
        let root = View()
        root.addSubview(View())
        return root
    }
}

public func runPortableApplicationBody() throws(UIError) {
    try Application.run {}
}

/// Matches a shortcut by position even when the layout changes the text.
public func matchesShortcut(_ event: Event, key: PhysicalKey) -> Bool {
    event.keyCode == key
}

/// Exposes the application's geometry through the umbrella import alone.
public func portableGeometry(origin: Point, size: Size, angle: Double) -> (Rect, Transform) {
    (Rect(origin: origin, size: size), .rotation(radians: angle))
}
