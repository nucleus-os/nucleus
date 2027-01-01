package import BitmeadowUI

/// One 32 by 60 table for the display and independent redraw checks.
/// Identical values at different positions share immutable paintings.
@MainActor
package final class LabelTable: View {
    package static let warm = 97
    package static let last = warm + 250
    private let cells = (0..<1920).map { _ in Label() }

    /// Reconstruct the last change of each label without replaying edits.
    package init(at step: Int) {
        super.init()
        for (id, label) in cells.enumerated() {
            let last = Self.interval(id).map { max(0, step - (step + id) % $0) } ?? 0
            label.text = Self.number(id, last)
            label.fontSize = 13
            label.textColor = Color(0.42, 0.43, 0.46, 1)
            addSubview(label)
            setIntrinsicSizeDependency(on: label, enabled: false)
        }
    }

    private static func number(_ id: Int, _ step: Int) -> String {
        "\(id * 37 % 900 + 100).\((id + step) % 10)"
    }

    private static func interval(_ id: Int) -> Int? {
        switch id * 7 % 16 {
        case 0: 1
        case 1, 2: 4
        case 3...6: 16
        default: nil
        }
    }

    package func advance(to step: Int) {
        for (id, label) in cells.enumerated() {
            guard let interval = Self.interval(id), (step + id).isMultiple(of: interval)
            else { continue }
            label.text = Self.number(id, step)
        }
    }

    package override func layout() {
        super.layout()
        let size = bounds.size
        for (id, label) in cells.enumerated() {
            label.frame = Rect(
                x: Double(id % 32) * size.width / 32 + 8,
                y: Double(id / 32) * size.height / 60 + 2,
                width: size.width / 32 - 12, height: 18)
        }
    }
}
