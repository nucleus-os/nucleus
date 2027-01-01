import Foundation
import Layers
import BitmeadowGeometry
import BitmeadowUI

#if os(Linux)
import Glibc
#else
import Darwin
#endif

@MainActor
private final class Label: View, ~Sendable {
    isolated deinit {}
    let measureText: (LayoutConstraints) -> Size

    init(_ measure: @escaping (LayoutConstraints) -> Size) {
        measureText = measure
        super.init()
        layoutStyle = LayoutStyle()
    }

    override func measure(_ constraints: LayoutConstraints) -> Size {
        measureText(constraints)
    }
}

@main
@MainActor
enum LayoutShapingReplay {
    private typealias Shape = @convention(c) (Int64) -> Int64

    static func main() throws {
        let context = UIContext(services: .inMemory(), runtimeHost: .inMemory())
        try context.construct { try replay() }
    }

    private static func replay() throws {
        #if os(Linux)
        let handle: UnsafeMutableRawPointer? = nil
        #else
        let handle = unsafe UnsafeMutableRawPointer(bitPattern: -2)
        #endif
        // Collider preloads shape.cpp for this process. layout_shape takes
        // an index into its immutable label table and returns a rounded advance.
        let shape = unsafe unsafeBitCast(dlsym(handle, "layout_shape")!, to: Shape.self)
        let expected = ProcessInfo.processInfo.environment["LAYOUT_ADVANCES"]!
            .split(whereSeparator: { !$0.isNumber }).map { Int64($0)! }
        var input = CommandLine.arguments.dropFirst(2).map { Int($0)! }.makeIterator()
        let count = input.next()!
        var text = (0..<count).map { _ in input.next()! }
        var queries = 0
        var shapes = 0
        var paragraphs = 0
        var paragraphShapes = 0
        let row = View(flow: .row, alignment: .start)
        var labels: [View] = []
        for index in text.indices {
            let node = Label { constraints in
                queries += 1
                precondition(constraints.maxWidth == .infinity)
                let label = text[index]
                let width = shape(Int64(label))
                shapes += 1
                precondition(width == expected[label])
                return Size(width: Double(width), height: 16)
            }
            row.addArrangedSubview(node)
            labels.append(node)
        }
        let paragraph = Label { constraints in
            paragraphs += 1
            let width = constraints.maxWidth
            precondition(width.isFinite)
            let line = Double(shape(Int64(expected.count - 1))) * 2
            paragraphShapes += 1
            let lines = (line / width).rounded(.up)
            return Size(width: min(width, line), height: lines * 16)
        }
        let column = View(flow: .column, alignment: .start)
        column.addArrangedSubview(paragraph)
        var record = "width,label_queries,label_shapes,paragraph_queries,paragraph_shapes\n"
        var previous: Int?
        while let width = input.next() {
            queries = 0
            shapes = 0
            paragraphs = 0
            paragraphShapes = 0
            let changes = input.next()!
            for _ in 0..<changes {
                let index = input.next()!
                text[index] = input.next()!
                labels[index].invalidateIntrinsicContentSize()
            }
            row.frame = Rect(x: 0, y: 0, width: Double(width), height: 16)
            row.layoutIfNeeded()
            let required = previous == nil ? count : changes
            precondition(queries == required && shapes == required)
            var x = 0.0
            for index in labels.indices {
                let frame = labels[index].layoutResult!.frame
                let advance = Double(expected[text[index]])
                precondition(frame.x == x && frame.size.width == advance)
                x += advance
            }
            let height = column.measure(LayoutConstraints(maxWidth: Double(width))).height
            precondition(height == (width < 2 * expected.last! ? 32 : 16))
            precondition(paragraphs == (previous == width ? 0 : 1) && paragraphShapes == paragraphs)
            record += "\(width),\(queries),\(shapes),\(paragraphs),\(paragraphShapes)\n"
            previous = width
        }
        try record.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
    }
}
