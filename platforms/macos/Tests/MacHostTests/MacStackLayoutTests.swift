#if os(macOS)
import AppKit
import NucleusUI
import Testing

@MainActor
@Suite struct MacStackLayoutTests {
    private final class AppleLeaf: NSView {
        override var intrinsicContentSize: NSSize { NSSize(width: 40, height: 40) }
    }

    private final class NativeLeaf: View {
        override var intrinsicContentSize: Size { Size(width: 40, height: 40) }
    }

    @Test func fillRespectsTheSamePrioritiesOnBothAxes() {
        let scene = WindowScene(inMemoryWindows: [])
        scene.uiContext.construct {
            for row in [true, false] {
                let axis: NSLayoutConstraint.Orientation = row ? .horizontal : .vertical
                let host = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 160))
                let reference = NSStackView()
                reference.translatesAutoresizingMaskIntoConstraints = false
                host.addSubview(reference)
                let widthConstraint = reference.widthAnchor.constraint(equalToConstant: 40)
                let heightConstraint = reference.heightAnchor.constraint(equalToConstant: 40)
                NSLayoutConstraint.activate([
                    widthConstraint, heightConstraint,
                    reference.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                    reference.topAnchor.constraint(equalTo: host.topAnchor),
                ])
                reference.orientation = row ? .horizontal : .vertical
                reference.distribution = .fill
                reference.spacing = 4
                reference.alignment = row ? .centerY : .centerX
                let stack = View(flow: row ? .row : .column, gap: 4, alignment: .center)
                for index in 0..<2 {
                    let priorities = LayoutPriorities(
                        hugging: index == 0 ? 200 : 250,
                        compressionResistance: index == 0 ? 800 : 750)
                    let apple = AppleLeaf(frame: .zero)
                    apple.setContentHuggingPriority(.init(Float(priorities.hugging)), for: axis)
                    apple.setContentCompressionResistancePriority(
                        .init(Float(priorities.compressionResistance)), for: axis)
                    reference.addArrangedSubview(apple)
                    reference.setVisibilityPriority(.mustHold, for: apple)
                    let native = NativeLeaf()
                    native.layoutStyle.grow = 1
                    if row {
                        native.layoutStyle.horizontalPriorities = priorities
                    } else {
                        native.layoutStyle.verticalPriorities = priorities
                    }
                    stack.addArrangedSubview(native)
                }
                for length in [84.0, 104, 64, 84] {
                    let width = row ? length : 40
                    let height = row ? 40 : length
                    widthConstraint.constant = width
                    heightConstraint.constant = height
                    host.layoutSubtreeIfNeeded()
                    #expect(reference.bounds.size == NSSize(width: width, height: height))
                    stack.arrange(in: Rect(x: 0, y: 0, width: width, height: height))
                    for (apple, native) in zip(reference.arrangedSubviews, stack.arrangedSubviews) {
                        let frame = apple.frame
                        let expected = Rect(
                            x: Double(frame.minX),
                            y: reference.isFlipped
                                ? Double(frame.minY) : height - Double(frame.maxY),
                            width: Double(frame.width), height: Double(frame.height))
                        #expect(expected == native.frame, "row \(row), length \(length)")
                    }
                }
            }
        }
    }
}
#endif
