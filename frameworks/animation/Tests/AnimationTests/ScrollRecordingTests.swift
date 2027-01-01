import Testing

@testable import BitmeadowAnimation

/// One recorded gesture on a real scroll view.
private struct Recording: Sendable {
    var name: String
    var limits: ScrollLimits
    var start: Double
    var rate: Double
    /// Milliseconds and what happened: a touch's phase and position, or a
    /// trackpad event's finger phase, momentum phase, distance and wheel flag.
    var inputs: [[Double]]
    /// Milliseconds, offset and points per second at each lift.
    var ends: [[Double]]
    /// Milliseconds and the offset shown.
    var frames: [[Double]]

    static func read(_ text: String) -> [Recording] {
        var result: [Recording] = []
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ")
            let rows = words.dropFirst().map { $0.split(separator: ":").map { Double($0)! } }
            switch words[0] {
            case "in": result[result.count - 1].inputs = rows
            case "end": result[result.count - 1].ends = rows
            case "at": result[result.count - 1].frames = rows
            default:
                let setup = rows[0]
                result.append(
                    Recording(
                        name: String(words[0]),
                        limits: ScrollLimits(
                            low: 0, high: setup[1] - setup[0], viewport: setup[0], isElastic: true),
                        start: setup[2], rate: setup[3] / 1000, inputs: [], ends: [], frames: []))
            }
        }
        return result
    }

    static let touch = read(touchRecordings)
    static let trackpad = read(trackpadRecordings)

    func frames(from start: Double, to end: Double) -> [[Double]] {
        frames.filter { $0[0] > start && $0[0] < end }
    }
}

private func nanoseconds(_ milliseconds: Double) -> UInt64 {
    UInt64(max(0, milliseconds + 1_000) * 1_000_000)
}

/// The largest distance from the engine's path to any frame, once the two are
/// lined up in time by at most a frame.
private func distance(
    of engine: ScrollEngine, from frames: [[Double]], heldFor hold: Double = 0, by reach: Double
) -> Double {
    var best = Double.infinity
    for shift in stride(from: -reach, through: reach, by: 1) {
        var worst = 0.0
        for frame in frames {
            // A recorder that moves only every other frame shows any offset
            // since the last one.
            let now = engine.offset(at: nanoseconds(frame[0] - shift))
            let before = engine.offset(at: nanoseconds(frame[0] - shift - hold))
            worst = max(worst, min(now, before) - frame[1], frame[1] - max(now, before))
        }
        best = min(best, worst)
    }
    return best
}

/// Scrolling feels as it does on Apple's platforms because it moves as it
/// does there: the engine is held to recordings of the real scroll views.
@Suite struct ScrollRecordingTests {
    /// Glides, returns, bounces and the end of each, for every lift.
    @Test func contentLetGoMovesAsUIScrollViewDoes() {
        for recording in Recording.touch {
            let downs = recording.inputs.filter { $0[1] == 0 }.map { $0[0] }
            for end in recording.ends {
                let next = downs.first { $0 > end[0] } ?? .infinity
                // Content held still inside its edges is not let go moving.
                let isPast = recording.limits.overscroll(end[1]) != 0
                let lift = recording.inputs.last { $0[0] <= end[0] }!
                let moved = recording.inputs.last { $0[0] < lift[0] && $0[1] == 1 }!
                guard isPast || lift[0] - moved[0] < 100 else { continue }
                var engine = ScrollEngine(limits: recording.limits)
                engine.hold(at: end[1], feel: .touch(retaining: recording.rate))
                engine.release(at: nanoseconds(end[0]), from: end[1], velocity: end[2])
                let worst = distance(
                    of: engine, from: recording.frames(from: end[0], to: next), by: 17)
                // One return peaks at 1.04: the reported release speed is noisy.
                #expect(worst < 1.05, "\(recording.name) at \(end[0]) ms: \(worst) points")
            }
        }
    }

    /// Pulls and catches: where the content is when the finger lifts.
    @Test func contentFollowsAFingerAsUIScrollViewDoes() {
        for recording in Recording.touch {
            for end in recording.ends {
                let lift = recording.inputs.last { $0[0] <= end[0] && $0[1] == 3 }!
                let down = recording.inputs.last { $0[0] < lift[0] && $0[1] == 0 }!
                let moves = recording.inputs.filter {
                    $0[0] > down[0] && $0[0] < lift[0] && $0[1] == 1
                }
                // A touch stops the content where the screen shows it.
                let caught = recording.frames.last { $0[0] <= down[0] + 34 }?[1]
                // The recognizer sometimes answers one sample late.
                let begins = moves.filter {
                    abs($0[2] - down[2]) > ScrollDragStart.distance
                }.prefix(2)
                let offsets = begins.map { begin in
                    var engine = ScrollEngine(limits: recording.limits)
                    engine.hold(at: caught ?? recording.start, feel: .touch())
                    engine.drag(by: begin[2] - moves.last![2])
                    return engine.offset(at: 0)
                }
                #expect(
                    offsets.contains { abs($0 - end[1]) < 1 },
                    "\(recording.name) let go at \(offsets), not \(end[1])")
            }
        }
    }

    /// The speed UIScrollView finds in the same touches.
    @Test func releaseSpeedIsUIScrollViews() {
        var total = 0.0
        var count = 0.0
        for recording in Recording.touch {
            for end in recording.ends where end[2] != 0 {
                var tracker = ScrollVelocityTracker()
                var previous: Double?
                for input in recording.inputs where input[0] <= end[0] {
                    if input[1] == 0 { tracker.reset() }
                    if input[1] == 3 { break }
                    if input[1] == 0 || input[2] != previous {
                        tracker.move(
                            by: (previous ?? input[2]) - input[2], at: nanoseconds(input[0]))
                    }
                    previous = input[2]
                }
                // Only the first lift: a later one follows other touches.
                guard end == recording.ends[0] else { continue }
                let share = abs(tracker.velocity / end[2] - 1)
                #expect(share < 0.09, "\(recording.name): \(tracker.velocity), not \(end[2])")
                total += share
                count += 1
            }
        }
        #expect(total / count < 0.02)
    }

    @Test func contentLetGoMovesAsNSScrollViewDoes() {
        for recording in Recording.trackpad {
            let begins = recording.inputs.filter { $0[1] == 1 }.map { $0[0] }
            for lift in recording.inputs where lift[1] == 4 {
                let next = begins.first { $0 > lift[0] } ?? .infinity
                // The view stops a glide when its events end.
                let ended = recording.inputs.first { $0[2] == 3 }?[0] ?? .infinity
                let frames = recording.frames(from: lift[0] + 4, to: min(next, ended))
                let recent = recording.inputs.filter {
                    $0[0] < lift[0] && $0[0] > lift[0] - 52 && $0[1] != 0
                }
                let glides = recording.inputs.contains { $0[2] != 0 }
                guard let from = recording.frames.last(where: { $0[0] <= lift[0] + 3 })?[1],
                    !frames.isEmpty, glides || recording.limits.overscroll(from) != 0
                else { continue }
                // The script moves the fingers 120 times a second.
                let speed =
                    recent.isEmpty
                    ? 0 : -recent.reduce(0) { $0 + $1[3] } / Double(recent.count) * 120
                // macOS measures the release itself, and not twice alike: the
                // same flick glided 810 and 834 points.
                var worst = Double.infinity
                for share in stride(from: 0.95, through: 1.05, by: 0.0025) {
                    var engine = ScrollEngine(limits: recording.limits)
                    engine.hold(at: from, feel: .trackpad)
                    engine.release(at: nanoseconds(lift[0]), from: from, velocity: speed * share)
                    worst = min(
                        worst, distance(of: engine, from: frames, heldFor: 16.7, by: 17))
                }
                #expect(worst < 2, "\(recording.name) at \(lift[0]) ms: \(worst) points")
            }
        }
    }

    @Test func contentFollowsATrackpadAsNSScrollViewDoes() {
        for recording in Recording.trackpad where recording.name.hasPrefix("pull") {
            var engine = ScrollEngine(limits: recording.limits, offset: recording.start)
            engine.hold(at: recording.start, feel: .trackpad)
            for input in recording.inputs where input[1] == 1 || input[1] == 2 {
                engine.drag(by: -input[3])
            }
            let lift = recording.inputs.last!
            let held = recording.frames.last { $0[0] <= lift[0] + 3 }![1]
            // NSScrollView moves in whole points past an edge.
            let offset = engine.offset(at: 0)
            #expect(abs(offset - held) < 3, "\(recording.name): \(offset), not \(held)")
        }
    }
}
