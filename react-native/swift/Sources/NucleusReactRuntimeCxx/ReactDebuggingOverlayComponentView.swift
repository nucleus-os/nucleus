import Foundation
package import NucleusUI

/// React Native's `DebuggingOverlay`: a view over the application that draws
/// the highlights the element inspector and React DevTools ask for. React
/// Native's development app container places it over the surface, and its
/// rectangles are in the overlay's own coordinates.
///
/// `highlightElements` fills each rectangle until `clearElementsHighlights`;
/// `highlightTraceUpdates` outlines each updated element in its color for a
/// moment, as React Native's iOS overlay does.
@MainActor
package final class ReactDebuggingOverlayComponentView: ReactBaseComponentView {
    /// How long a trace update's outline stays.
    static let traceUpdateDuration: Duration = .seconds(2)
    static let elementHighlightColor = Color(200.0 / 255, 230.0 / 255, 1, 0.8)

    private let overlay = ReactDebuggingOverlayView()
    private var traceExpiry: Task<Void, Never>?

    init(tag: Int, componentName: String, nativeID: String) {
        let hostView = ReactHostView(reactTag: tag)
        overlay.isHitTestingEnabled = false
        hostView.addSubview(overlay)
        super.init(tag: tag, componentName: componentName, nativeID: nativeID, hostView: hostView)
        // The overlay only draws; input goes to what is beneath it.
        hostView.isHitTestingEnabled = false
    }

    isolated deinit {
        traceExpiry?.cancel()
    }

    /// The element highlights it draws.
    package var elementHighlights: [Rect] { overlay.elements }
    /// The trace update outlines it draws, with their colors.
    package var traceUpdates: [(rect: Rect, color: Color)] { overlay.traceUpdates }

    package override func apply(_ snapshot: MountComponentSnapshot) {
        super.apply(snapshot)
        overlay.frame = Rect(origin: .zero, size: view.frame.size)
    }

    package override func receiveCommand(_ name: String, arguments: ReactCommandArguments) {
        switch name {
        case "highlightElements":
            overlay.elements = (arguments.array(at: 0) ?? []).compactMap(Self.rectangle)
        case "clearElementsHighlights":
            overlay.elements = []
        case "highlightTraceUpdates":
            overlay.traceUpdates = (arguments.array(at: 0) ?? []).compactMap { update in
                guard let rect = update["rectangle"].flatMap(Self.rectangle) else { return nil }
                let color = update["color"]?.numberValue.map {
                    Color(argb: Int32(truncatingIfNeeded: Int64($0)))
                }
                return (rect, color ?? Color(1, 0, 1, 1))
            }
            traceExpiry?.cancel()
            traceExpiry = Task { [weak self] in
                try? await Task.sleep(for: Self.traceUpdateDuration)
                guard !Task.isCancelled else { return }
                self?.overlay.traceUpdates = []
            }
        default:
            break
        }
    }

    private static func rectangle(_ value: ReactCommandArguments.Value) -> Rect? {
        guard let x = value["x"]?.numberValue, let y = value["y"]?.numberValue,
            let width = value["width"]?.numberValue, let height = value["height"]?.numberValue
        else { return nil }
        return Rect(x: x, y: y, width: width, height: height)
    }
}

/// The drawing of a `DebuggingOverlay`.
@MainActor
final class ReactDebuggingOverlayView: View {
    var elements: [Rect] = [] {
        didSet { setNeedsDisplay() }
    }
    var traceUpdates: [(rect: Rect, color: Color)] = [] {
        didSet { setNeedsDisplay() }
    }

    override func draw(in context: GraphicsContext) {
        for rect in elements {
            context.fill(
                rect, with: .color(ReactDebuggingOverlayComponentView.elementHighlightColor))
        }
        for update in traceUpdates {
            context.strokeRect(
                update.rect.insetBy(dx: 1, dy: 1), color: update.color, cornerRadius: 0, width: 2)
        }
    }
}
