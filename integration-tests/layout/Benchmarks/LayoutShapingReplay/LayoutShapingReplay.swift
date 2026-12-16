import Aufbau
import Foundation

#if os(Linux)
import Glibc
#else
import Darwin
#endif

@main
enum LayoutShapingReplay {
    private typealias Shape = @convention(c) (Int64) -> Int64

    static func main() throws {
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
        let tree = LayoutTree()
        let row = tree.create(style: LayoutStyle(flow: .row))
        var labels: [LayoutNode] = []
        for index in text.indices {
            let node = tree.create { proposal in
                queries += 1
                precondition(proposal.width.available == .unbounded)
                let label = text[index]
                let width = shape(Int64(label))
                shapes += 1
                precondition(width == expected[label])
                return LayoutMetrics(size: LayoutSize(width: Double(width), height: 16))
            }
            try tree.insert(node, into: row)
            labels.append(node)
        }
        let paragraph = tree.create { proposal in
            paragraphs += 1
            guard case .limited(let width) = proposal.width.available else { preconditionFailure() }
            let line = Double(shape(Int64(expected.count - 1))) * 2
            paragraphShapes += 1
            let lines = (line / width).rounded(.up)
            return LayoutMetrics(size: LayoutSize(width: min(width, line), height: lines * 16))
        }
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
                try tree.invalidateMeasurement(of: labels[index])
            }
            try tree.layout(
                row, proposal: LayoutProposal(width: LayoutAxis(definite: Double(width))))
            let required = previous == nil ? count : changes
            precondition(queries == required && shapes == required)
            var x = 0.0
            for index in labels.indices {
                let frame = try tree.result(of: labels[index])!.frame
                let advance = Double(expected[text[index]])
                precondition(frame.x == x && frame.size.width == advance)
                x += advance
            }
            try tree.layout(
                paragraph,
                proposal: LayoutProposal(width: LayoutAxis(available: .limited(Double(width)))))
            let height = try tree.result(of: paragraph)!.frame.size.height
            precondition(height == (width < 2 * expected.last! ? 32 : 16))
            precondition(paragraphs == (previous == width ? 0 : 1) && paragraphShapes == paragraphs)
            record += "\(width),\(queries),\(shapes),\(paragraphs),\(paragraphShapes)\n"
            previous = width
        }
        try record.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
    }
}
