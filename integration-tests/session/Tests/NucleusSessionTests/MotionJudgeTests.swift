import Testing

/// The motion judge over frames made up here: it passes a slide that eases
/// in and settles with an overshoot, and fails one frame of the content at
/// its end before the slide reaches it.
@Suite(.kmsTier)
struct MotionJudgeTests {
    private let start = PixelRect(minX: 0, minY: 100, maxX: 399, maxY: 699)
    private let end = PixelRect(minX: 500, minY: 0, maxX: 999, maxY: 349)

    /// The content at `progress` from start to end.
    private func content(at progress: Double) -> PixelRect {
        func lerp(_ from: Int, _ to: Int) -> Int {
            Int((Double(from) + (Double(to) - Double(from)) * progress).rounded())
        }
        return PixelRect(
            minX: lerp(start.minX, end.minX), minY: lerp(start.minY, end.minY),
            maxX: lerp(start.maxX, end.maxX), maxY: lerp(start.maxY, end.maxY))
    }

    private func frames(_ progress: [Double]) -> [MotionJudge.Frame] {
        progress.enumerated().map {
            MotionJudge.Frame(number: UInt64(10 + $0.offset), content: content(at: $0.element))
        }
    }

    private let slide = [0.0, 0.04, 0.15, 0.35, 0.6, 0.82, 0.96, 1.06, 1.08, 1.03, 1.0]

    @Test func aSlideThatSettlesPasses() {
        let problems = MotionJudge(start: start, end: end).judge(frames(slide))
        #expect(problems.isEmpty, "\(problems)")
    }

    @Test func oneFrameAtItsEndBeforeTheSlideFails() {
        var flashed = slide
        flashed.insert(1.0, at: 2)
        let problems = MotionJudge(start: start, end: end).judge(frames(flashed))
        #expect(problems.contains { $0.index == 3 && $0.message.contains("went back") })
    }

    @Test func edgesThatDisagreeFail() {
        var recorded = frames(slide)
        // The content's left edge already where it ends, the rest mid-slide:
        // a texture shown at its new size before its frame moved.
        recorded[4].content = PixelRect(
            minX: end.minX, minY: content(at: 0.6).minY, maxX: content(at: 0.6).maxX,
            maxY: content(at: 0.6).maxY)
        let problems = MotionJudge(start: start, end: end).judge(recorded)
        #expect(problems.contains { $0.index == 4 && $0.message.contains("left edge") })
    }

    @Test func aLostFrameAndAFrameWithoutContentFail() {
        var recorded = frames(slide)
        recorded[5].number += 1
        recorded[7].content = nil
        let messages = MotionJudge(start: start, end: end).judge(recorded).map(\.message)
        #expect(messages.contains { $0.contains("lost frames") })
        #expect(messages.contains { $0.contains("shows no content") })
    }
}
