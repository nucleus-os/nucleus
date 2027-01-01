#if os(macOS)
import AppKit
import BitmeadowUI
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

    @Test func wrappingColumnGivesRemainingSpaceToTheBody() {
        let text = "A paragraph across several lines of text."
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 480))
        let reference = NSStackView()
        reference.translatesAutoresizingMaskIntoConstraints = false
        reference.orientation = .vertical
        reference.alignment = .leading
        reference.spacing = 6
        reference.distribution = .fill
        let title = NSTextField(wrappingLabelWithString: text)
        let body = AppleLeaf(frame: .zero)
        body.setContentHuggingPriority(.init(100), for: .vertical)
        host.addSubview(reference)
        let width = reference.widthAnchor.constraint(equalToConstant: 240)
        for child: NSView in [title, body] {
            reference.addArrangedSubview(child)
            reference.setVisibilityPriority(.mustHold, for: child)
            child.widthAnchor.constraint(equalTo: reference.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            width, reference.heightAnchor.constraint(equalToConstant: 480),
            reference.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            reference.topAnchor.constraint(equalTo: host.topAnchor),
        ])

        let column = View(axis: .vertical, spacing: 6)
        let label = Label(text)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byWordWrapping
        label.numberOfLines = 8
        let content = View()
        content.layoutStyle.verticalPriorities.hugging = 100
        column.replaceArrangedSubviews(with: [label, content])
        var narrow: [(Double, Double)] = []
        for scale in [1.0, 1.5, 1.0] {
            column.uiContext.updateEnvironment(.init(textScale: scale))
            title.font = .systemFont(ofSize: 12 * scale)
            var heights: [(Double, Double)] = []
            for offer in [240.0, 104.0, 240.0] {
                width.constant = offer
                title.preferredMaxLayoutWidth = offer
                host.layoutSubtreeIfNeeded()
                column.arrange(in: Rect(width: offer, height: 480))
                #expect(reference.bounds.size == NSSize(width: offer, height: 480))
                #expect(title.frame.height == title.intrinsicContentSize.height)
                #expect(body.frame.height == 474 - title.frame.height)
                let measured = label.measure(LayoutConstraints(maxWidth: offer))
                #expect(label.frame.height == measured.height)
                #expect(content.frame.y == label.frame.height + 6)
                #expect(content.frame.height == 474 - label.frame.height)
                let corner = NSPoint(x: offer - 1, y: reference.isFlipped ? 479 : 1)
                #expect(host.hitTest(host.convert(corner, from: reference)) === body)
                #expect(column.hitTest(Point(x: offer - 1, y: 479)) === content)
                heights.append((title.frame.height, label.frame.height))
            }
            #expect(heights[1].0 > heights[0].0 && heights[1].1 > heights[0].1)
            #expect(heights[0].0 == heights[2].0 && heights[0].1 == heights[2].1)
            narrow.append(heights[1])
        }
        #expect(narrow[1].0 > narrow[0].0 && narrow[1].1 > narrow[0].1)
        #expect(narrow[0].0 == narrow[2].0 && narrow[0].1 == narrow[2].1)
    }

    @Test(arguments: [false, true]) func multilineTextAlignsTheRequestedBaseline(last: Bool) {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 100))
        let reference = NSStackView()
        reference.translatesAutoresizingMaskIntoConstraints = false
        reference.orientation = .horizontal
        reference.alignment = last ? .lastBaseline : .firstBaseline
        reference.spacing = 6
        reference.distribution = .fillEqually
        host.addSubview(reference)
        NSLayoutConstraint.activate([
            reference.widthAnchor.constraint(equalToConstant: 240),
            reference.heightAnchor.constraint(equalToConstant: 100),
            reference.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            reference.topAnchor.constraint(equalTo: host.topAnchor),
        ])
        let row = View(
            axis: .horizontal, spacing: 6, alignment: last ? .lastBaseline : .firstBaseline,
            distribution: .fillEqually)
        var apple: [NSTextField] = []
        var labels: [Label] = []
        for (text, size) in [("One\nTwo", 12), ("Value", 18)] {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = .systemFont(ofSize: CGFloat(size))
            reference.addArrangedSubview(field)
            reference.setVisibilityPriority(.mustHold, for: field)
            apple.append(field)
            let label = Label(text)
            label.numberOfLines = 2
            label.lineBreakMode = .byWordWrapping
            label.font = .systemFont(ofSize: Float(size))
            row.addArrangedSubview(label)
            labels.append(label)
        }
        host.layoutSubtreeIfNeeded()
        row.arrange(in: Rect(width: 240, height: 100))
        let expected = apple.map { field in
            let top = reference.isFlipped ? field.frame.minY : 100 - field.frame.maxY
            let offset =
                last
                ? field.frame.height - field.lastBaselineOffsetFromBottom
                : field.firstBaselineOffsetFromTop
            return top + offset
        }
        let actual = labels.map { label in
            let offset =
                last
                ? label.frame.height - label.lastBaselineOffsetFromBottom
                : label.firstBaselineOffsetFromTop
            return label.frame.y + offset
        }
        #expect(apple[0].frame.height > apple[1].frame.height)
        #expect(labels[0].frame.height > labels[1].frame.height)
        #expect(abs(expected[0] - expected[1]) < 0.001)
        #expect(abs(actual[0] - actual[1]) < 0.001)
    }

    @Test(arguments: [2, 3], [false, true])
    func sharedDistributionsOnBothAxes(count: Int, rightToLeft: Bool) {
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
                host.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
                reference.userInterfaceLayoutDirection = host.userInterfaceLayoutDirection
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
                stack.layoutDirection = rightToLeft ? .rightToLeft : .leftToRight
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
                        let center = NSPoint(x: frame.midX, y: frame.midY)
                        #expect(host.hitTest(host.convert(center, from: reference)) === apple)
                        let point = Point(x: frame.midX, y: expected.y + expected.height / 2)
                        #expect(stack.hitTest(point) === native)
                    }
                }
            }
        }
    }
}
#endif
