import CxxStdlib
import NucleusReactRuntimeCxxBridge
package import NucleusUI
import NucleusUIEmbedder

/// A mounted paragraph: React Native's `Text`, drawn through NucleusUI's text
/// system from the same description Fabric measured it with.
///
/// A press reaches the nested `Text` under it, and a `selectable` paragraph
/// lets the reader drag to select its text and copy it.
@MainActor
package final class ReactParagraphView: ReactHostView {
    package var paragraph: ReactParagraph? {
        didSet {
            guard paragraph != oldValue else { return }
            cachedLayout = nil
            if paragraph?.selectable != true { selection = nil }
            setNeedsDisplay()
        }
    }

    /// The paragraph's text, every run in order.
    package var text: String { paragraph?.fragments.map(\.text).joined() ?? "" }

    /// The selected UTF-16 range of a selectable paragraph's text.
    package private(set) var selection: Range<Int>? {
        didSet { if selection != oldValue { setNeedsDisplay() } }
    }
    private var selectionAnchor: Int?
    private var cachedLayout: (width: Double, layout: TextLayout)?

    package override var intrinsicContentSize: Size {
        layout(width: nil)?.intrinsicSize ?? .zero
    }

    package override func draw(in context: GraphicsContext) {
        guard let layout = layout(width: frame.size.width) else { return }
        let rect = Rect(origin: .zero, size: layout.intrinsicSize)
        if let selection, !selection.isEmpty {
            let rects = layout.selectionRects(
                forUTF16Range: selection, in: uiContext.services.textSystem)
            for selected in rects {
                context.fill(selected.rect, with: .color(Color(0.2, 0.45, 1, 0.3)))
            }
        }
        context.draw(layout, in: rect)
    }

    /// The nested `Text` a press at `location` reaches.
    package override func reactTag(at location: Point) -> Int {
        guard let paragraph, let layout = layout(width: frame.size.width),
            let position = layout.glyphPosition(at: location, in: uiContext.services.textSystem)
        else { return reactTag }
        return paragraph.tag(atUTF16Offset: position.utf16Offset) ?? reactTag
    }

    // MARK: Selection

    package override var acceptsFirstResponder: Bool { paragraph?.selectable == true }

    package override func handleEvent(_ event: Event) -> EventHandling {
        guard paragraph?.selectable == true else { return super.handleEvent(event) }
        switch event.type {
        case .pointerDown:
            _ = super.handleEvent(event)
            selectionAnchor = offset(at: event.location)
            selection = nil
            window?.makeFirstResponder(self)
            return .capture
        case .pointerDragged:
            _ = super.handleEvent(event)
            if let selectionAnchor, let offset = offset(at: event.location) {
                selection = min(selectionAnchor, offset)..<max(selectionAnchor, offset)
            }
            return .handled
        case .pointerUp, .pointerCancelled:
            selectionAnchor = nil
            return super.handleEvent(event)
        case .keyDown
        where event.modifierFlags.contains(.command) && event.characters?.lowercased() == "c":
            copySelection()
            return .handled
        default:
            return super.handleEvent(event)
        }
    }

    /// Copies the selected text to the pasteboard.
    package func copySelection() {
        guard let selection, !selection.isEmpty else { return }
        let utf16 = Array(text.utf16)
        let bounded = max(0, selection.lowerBound)..<min(utf16.count, selection.upperBound)
        guard !bounded.isEmpty else { return }
        let copied = String(decoding: utf16[bounded], as: UTF16.self)
        let pasteboard = uiContext.services.pasteboard
        Task { try? await pasteboard.writeString(copied) }
    }

    private func offset(at location: Point) -> Int? {
        layout(width: frame.size.width)?
            .glyphPosition(at: location, in: uiContext.services.textSystem)?.utf16Offset
    }

    private func layout(width: Double?) -> TextLayout? {
        guard let paragraph, !paragraph.fragments.isEmpty else { return nil }
        let containerWidth = width.flatMap { $0 > 0 ? $0 : nil }
        if let width = containerWidth, let cachedLayout, cachedLayout.width == width {
            return cachedLayout.layout
        }
        let layout = paragraph.layout(
            containerWidth: containerWidth, textSystem: uiContext.services.textSystem)
        if let width = containerWidth { cachedLayout = (width, layout) }
        return layout
    }
}
