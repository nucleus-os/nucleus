/// Judges a window motion frame by frame, from where a recording shows the
/// window's content in each frame. One spring drives a motion's frame, so
/// every edge that moves is at the same progress from start to end in each
/// frame, and the progress only grows, but for the spring's settle at the
/// end. A frame that shows the content where the motion ends before its
/// progress gets there, the flash of a texture at its destination, breaks
/// that order.
struct MotionJudge {
    /// A frame's number and where it shows the content; nil when it shows
    /// none.
    struct Frame {
        var number: UInt64
        var content: PixelRect?
    }

    /// What one frame broke, by its index in the frames judged.
    struct Problem: CustomStringConvertible {
        var index: Int
        var message: String

        var description: String { "frame \(index): \(message)" }
    }

    var start: PixelRect
    var end: PixelRect
    /// How far progress may fall below the furthest it reached, or below the
    /// end once it overshot, as the spring settles.
    var settleTolerance = 0.03
    /// How far the spring may overshoot the end, as progress.
    var overshoot = 0.15

    /// How far each frame is from start to end: the median of its moving
    /// edges' progress; nil for a frame without content or a motion whose
    /// content does not move.
    func progress(_ frame: Frame) -> Double? {
        let moving = edges.filter { abs($0.end - $0.start) >= 4 }
        guard let content = frame.content, !moving.isEmpty else { return nil }
        let sorted = moving.map { $0.progress($0.of(content)) }.sorted()
        return sorted[sorted.count / 2]
    }

    /// Every problem in `frames`, in order.
    func judge(_ frames: [Frame]) -> [Problem] {
        var problems: [Problem] = []
        for (index, (frame, previous)) in zip(frames.dropFirst(), frames).enumerated()
        where frame.number != previous.number &+ 1 {
            problems.append(
                Problem(
                    index: index + 1,
                    message: "the recording lost frames \(previous.number + 1)..<\(frame.number)"))
        }
        let moving = edges.filter { abs($0.end - $0.start) >= 4 }
        var last: Double?
        for (index, frame) in frames.enumerated() {
            guard let content = frame.content else {
                problems.append(Problem(index: index, message: "shows no content"))
                continue
            }
            guard !moving.isEmpty else { continue }
            let progress = moving.map { edge in
                (value: edge.progress(edge.of(content)), slack: 3 / abs(edge.end - edge.start))
            }
            let sorted = progress.map(\.value).sorted()
            let median = sorted[sorted.count / 2]
            for (edge, edgeProgress) in zip(moving, progress)
            where abs(edgeProgress.value - median) > max(0.1, edgeProgress.slack) {
                problems.append(
                    Problem(
                        index: index,
                        message:
                            "\(edge.name) edge at progress \(Self.format(edgeProgress.value)) while the others are at \(Self.format(median)): \(content), from \(start) to \(end)"
                    ))
            }
            if median < -0.05 || median > 1 + overshoot {
                problems.append(
                    Problem(
                        index: index,
                        message:
                            "content at progress \(Self.format(median)), outside its motion: \(content), from \(start) to \(end)"
                    ))
            }
            if let last, median < min(last, 1) - settleTolerance {
                problems.append(
                    Problem(
                        index: index,
                        message:
                            "content went back from progress \(Self.format(last)) to \(Self.format(median)): \(content), from \(start) to \(end)"
                    ))
            }
            last = max(last ?? median, median)
        }
        return problems
    }

    private struct Edge {
        var name: String
        var start: Double
        var end: Double
        var of: (PixelRect) -> Double

        func progress(_ value: Double) -> Double { (value - start) / (end - start) }
    }

    private var edges: [Edge] {
        [
            Edge(name: "left", start: Double(start.minX), end: Double(end.minX)) {
                Double($0.minX)
            },
            Edge(name: "top", start: Double(start.minY), end: Double(end.minY)) {
                Double($0.minY)
            },
            Edge(name: "right", start: Double(start.maxX), end: Double(end.maxX)) {
                Double($0.maxX)
            },
            Edge(name: "bottom", start: Double(start.maxY), end: Double(end.maxY)) {
                Double($0.maxY)
            },
        ]
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
