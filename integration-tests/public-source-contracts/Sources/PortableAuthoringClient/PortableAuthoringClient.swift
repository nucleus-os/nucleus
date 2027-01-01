import Bitmeadow

private struct Overlay: LayoutContainer {
    func layout(in constraints: LayoutConstraints, children: borrowing LayoutChildren) -> Size {
        var size = Size.zero
        for i in children.indices {
            let limits = constraints.looseningMinima
            let answer = children.measure(i, in: limits)
            children.place(i, at: .zero, in: limits)
            size.width = max(size.width, answer.size.width)
            size.height = max(size.height, answer.size.height)
        }
        return size
    }
}

@MainActor
public func makePortableViewHierarchy() -> View {
    let scene = WindowScene(inMemoryWindows: [])
    return scene.uiContext.construct {
        let root = View(axis: .horizontal, spacing: 4)
        root.setArrangedBody {
            View().layoutStyle {
                $0.width = .points(12)
                $0.horizontalPriorities = LayoutPriorities(hugging: 500)
            }
            View()
        }
        root.arrange(in: Rect(x: 0, y: 0, width: 64, height: 32))
        precondition(root.arrangedSubviews.last?.frame.size.width == 48)
        root.layoutContainer = Overlay()
        root.layoutIfNeeded()
        precondition(root.arrangedSubviews.last?.frame.x == 0)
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

/// Checks the size and encodes one point through the application facade.
public func makePointPayload() -> [UInt8]? {
    let header = PaintPayloadHeader(verbCount: 1, pointCount: 2)
    var blob: [UInt8] = []
    guard let count = PaintPayload.byteCount(for: header),
        let slice = PaintPayload.append(to: &blob, verbs: [.move], points: [1, 2]),
        slice.length == count
    else { return nil }
    return blob
}

/// Construct a portable color through the application facade.
public func makePortableColor() -> Color {
    Color(0.25, 0.5, 0.75, 1)
}

/// Name the same timing curve the view animator accepts.
public func makePortableTiming(curve: AnimationCurve) -> AnimationTiming {
    AnimationTiming(duration: 0.5, curve: curve)
}

/// Shapes text through the application's installed typography backend.
@MainActor
public func portableText(_ text: String, system: TextSystem) -> TextLayout {
    TextLayout(text: text, font: .systemFont(ofSize: 14), textSystem: system)
}

/// Transfers an opaque drag representation using only the umbrella import.
@MainActor
public func portableDragBytes(_ bytes: [UInt8]) async throws -> [UInt8] {
    let type = "application/octet-stream"
    let source = DragSourceConfiguration(payloadProviders: [type: { bytes }])
    let data = try await source.payloadProviders[type]!()
    return DragPayload(contentType: type, data: data).data
}

/// Replace one supplementary character using the editor's UTF-16 offsets.
public func editPortableText() -> String {
    var model = TextEditorModel(text: "a😀b")
    model.setSelection(TextSelection(anchor: 1, head: 3))
    model.insert("é")
    return model.text
}
