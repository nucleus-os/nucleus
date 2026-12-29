#if os(macOS)
import AppKit
import NucleusUI
import Testing
import UITestSupport

@MainActor
@Suite(.uiContext) struct MacStackLayoutTests {
    private final class AppleLeaf: NSView {
        var preferred = NSSize(width: 40, height: 40)
        override var intrinsicContentSize: NSSize { preferred }
    }

    private final class NativeLeaf: View {
        var preferred = Size(width: 40, height: 40)
        override var intrinsicContentSize: Size { preferred }
    }

    @Test func fieldAbsorbsSurplusAndCompressionBetweenLabelAndButton() {
        // The two text systems and button bezels have different intrinsic
        // sizes. Compare how each row departs from its own natural width.
        let apple: [NSControl] = [
            NSTextField(labelWithString: "Name"),
            NSTextField(string: "Search here"),
            NSButton(title: "OK", target: nil, action: nil),
        ]
        let native: [View] = [Label("Name"), TextField(string: "Search here"), Button(title: "OK")]
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 64))
        let reference = NSStackView()
        reference.translatesAutoresizingMaskIntoConstraints = false
        reference.orientation = .horizontal
        reference.alignment = .centerY
        reference.spacing = 6
        reference.distribution = .fill
        host.addSubview(reference)
        let stack = View(axis: .horizontal, spacing: 6, alignment: .center)
        for i in native.indices {
            let priorities = LayoutPriorities(
                hugging: i == 1 ? 200 : 250, compressionResistance: i == 1 ? 500 : 750)
            apple[i].setContentHuggingPriority(.init(Float(priorities.hugging)), for: .horizontal)
            apple[i].setContentCompressionResistancePriority(
                .init(Float(priorities.compressionResistance)), for: .horizontal)
            reference.addArrangedSubview(apple[i])
            reference.setVisibilityPriority(.mustHold, for: apple[i])
            native[i].layoutStyle.horizontalPriorities = priorities
            stack.addArrangedSubview(native[i])
        }
        // An editable NSTextField can return NSView.noIntrinsicMetric.
        // Supply the same preferred width and resistance as the native field.
        var appleWidth = 12.0
        for i in apple.indices {
            let preferred = apple[i].intrinsicContentSize.width
            if preferred == NSView.noIntrinsicMetric {
                let size = native[i].intrinsicContentSize.width
                let compression = apple[i].widthAnchor.constraint(
                    greaterThanOrEqualToConstant: size)
                let hugging = apple[i].widthAnchor.constraint(lessThanOrEqualToConstant: size)
                compression.priority = apple[i].contentCompressionResistancePriority(
                    for: .horizontal)
                hugging.priority = apple[i].contentHuggingPriority(for: .horizontal)
                NSLayoutConstraint.activate([compression, hugging])
                appleWidth += size
            } else {
                appleWidth += Double(preferred)
            }
        }
        let nativeWidth = native.reduce(12.0) { $0 + $1.intrinsicContentSize.width }
        let width = reference.widthAnchor.constraint(equalToConstant: appleWidth)
        NSLayoutConstraint.activate([
            width, reference.heightAnchor.constraint(equalToConstant: 64),
            reference.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            reference.topAnchor.constraint(equalTo: host.topAnchor),
        ])
        var natural: [Double] = []
        for delta in [0.0, 28, -8, 0] {
            width.constant = appleWidth + delta
            host.layoutSubtreeIfNeeded()
            #expect(reference.bounds.width == width.constant)
            stack.arrange(in: Rect(width: nativeWidth + delta, height: 64))
            if natural.isEmpty { natural = apple.map { Double($0.frame.width) } }
            for i in native.indices {
                let referenceChange = Double(apple[i].frame.width) - natural[i]
                let change = native[i].frame.width - native[i].intrinsicContentSize.width
                #expect(
                    abs(change - referenceChange) < 0.001,
                    "control \(i), delta \(delta), native \(change), AppKit \(referenceChange)")
                #expect(abs(change - (i == 1 ? delta : 0)) < 0.001)
            }
        }
    }

    @Test(arguments: [2, 3]) func sharedDistributionsOnBothAxes(count: Int) {
        let distributions: [(StackDistribution, NSStackView.Distribution)] = [
            (.fill, .fill), (.fillEqually, .fillEqually),
            (.fillProportionally, .fillProportionally),
            (.equalSpacing, .equalSpacing),
        ]
        for (distribution, appleDistribution) in distributions {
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
                reference.distribution = appleDistribution
                reference.spacing = 4
                reference.alignment = row ? .centerY : .centerX
                let stack = View(
                    axis: row ? .horizontal : .vertical, spacing: 4, alignment: .center,
                    distribution: distribution)
                for index in 0..<count {
                    let priorities = LayoutPriorities(
                        hugging: index == 0 && (distribution == .fill || count == 3) ? 249 : 250,
                        compressionResistance: index == count - 1 ? 750 : 800)
                    let apple = AppleLeaf(frame: .zero)
                    let native = NativeLeaf()
                    if distribution == .fillProportionally {
                        let length = [24.0, 56, 40][index]
                        native.preferred = Size(width: row ? length : 40, height: row ? 40 : length)
                        apple.preferred = NSSize(
                            width: native.preferred.width, height: native.preferred.height)
                    }
                    apple.setContentHuggingPriority(.init(Float(priorities.hugging)), for: axis)
                    apple.setContentCompressionResistancePriority(
                        .init(Float(priorities.compressionResistance)), for: axis)
                    reference.addArrangedSubview(apple)
                    reference.setVisibilityPriority(.mustHold, for: apple)
                    if row {
                        native.layoutStyle.horizontalPriorities = priorities
                    } else {
                        native.layoutStyle.verticalPriorities = priorities
                    }
                    stack.addArrangedSubview(native)
                }
                let preferred = Double(count * 44 - 4)
                let change = Double(count * 10)
                for length in [preferred, preferred + change, preferred - change, preferred] {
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
                        #expect(
                            expected == native.frame,
                            "\(distribution), row \(row), length \(length)")
                    }
                }
            }
        }
    }
}
#endif
