#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#elseif arch(wasm32)
import WasmLibc
#elseif os(Windows)
import CRT
#endif

/// The constants that make scrolling feel as it does on Apple's platforms.
///
/// They come from recordings of `UIScrollView` and `NSScrollView`, which
/// `ScrollRecordingTests` holds the engine to.
package struct ScrollFeel: Equatable, Sendable {
    package enum Glide: Equatable, Sendable {
        /// The share of its speed a glide keeps each millisecond.
        case retaining(Double)
        case quartic
    }

    /// The share of the finger's movement content follows just past an edge.
    package var resistance: Double
    /// How fast content let go past an edge returns, per second.
    package var returnRate: Double
    /// How fast a glide that ran past an edge returns, per second.
    package var bounceRate: Double
    /// The share of the fingers' velocity content let go past an edge keeps.
    package var releaseVelocity: Double
    /// The share of its velocity a glide keeps on its way past an edge.
    package var edgeVelocity: Double
    package var glide: Glide
    /// The least speed that glides, in points per second.
    package var minimumGlideSpeed: Double

    /// A finger on the content, as `UIScrollView` follows it.
    package static func touch(retaining share: Double = 0.998) -> ScrollFeel {
        ScrollFeel(
            resistance: 0.55, returnRate: 10.1, bounceRate: 11, releaseVelocity: 0.95,
            edgeVelocity: 1,
            glide: .retaining(share), minimumGlideSpeed: 250)
    }

    /// Fingers on a trackpad, as `NSScrollView` follows them.
    package static let trackpad = ScrollFeel(
        resistance: 0.075, returnRate: 12.5, bounceRate: 12.5, releaseVelocity: 0.31,
        edgeVelocity: 0.31,
        glide: .quartic, minimumGlideSpeed: 30)

    /// The glide that `velocity` starts at `position` with no edge in reach.
    func glide(from position: Double, velocity: Double) -> ScrollPath.Stretch {
        let speed = abs(velocity)
        switch glide {
        case .retaining(let share):
            // Apple moves the content once a millisecond, so its glide falls
            // short of the continuous one by the first of those steps. It
            // stops at ten points per second.
            let rate = -1_000 * log(share)
            let distance = velocity / 1_000 * share / (1 - share)
            let duration = max(0, log(speed / 10) / rate)
            return ScrollPath.Stretch(
                curve: .exponential(from: position, distance: distance, rate: rate),
                duration: duration, end: position + distance * (1 - exp(-rate * duration)))
        case .quartic:
            let duration = cbrt(speed) / 16
            let distance = velocity * duration / 4
            return ScrollPath.Stretch(
                curve: .quartic(from: position, distance: distance, duration: duration),
                duration: duration, end: position + distance)
        }
    }

    /// A glide from `position` that keeps this feel and rests at `target`, or
    /// nil when no such glide starts at `velocity`.
    func glide(from position: Double, velocity: Double, to target: Double) -> ScrollPath.Stretch? {
        let natural = glide(from: position, velocity: velocity)
        let share = (target - position) / (natural.end - position)
        // Much further or nearer than it would go by itself, a glide would
        // crawl or jerk.
        guard share.isFinite, share > 0.3, share < 1.5 else { return nil }
        switch natural.curve {
        case .exponential(let from, let distance, let rate):
            return ScrollPath.Stretch(
                curve: .exponential(from: from, distance: distance * share, rate: rate / share),
                duration: natural.duration * share, end: target)
        case .quartic(let from, let distance, let duration):
            return ScrollPath.Stretch(
                curve: .quartic(from: from, distance: distance * share, duration: duration * share),
                duration: duration * share, end: target)
        case .settle:
            return nil
        }
    }
}

/// How far one axis of a scroll view moves, and what happens at its edges.
package struct ScrollLimits: Equatable, Sendable {
    package var low: Double
    package var high: Double
    /// The visible length, which resistance is measured against.
    package var viewport: Double
    /// Whether content follows a drag past an edge and returns.
    package var isElastic: Bool

    package init(low: Double, high: Double, viewport: Double, isElastic: Bool) {
        self.low = low
        self.high = max(low, high)
        self.viewport = max(1, viewport)
        self.isElastic = isElastic
    }

    package func clamp(_ offset: Double) -> Double { min(max(low, offset), high) }

    /// How far `offset` lies past an edge: negative before the low one.
    package func overscroll(_ offset: Double) -> Double { offset - clamp(offset) }
}

/// One axis of a scroll session: where the content is, what moves it and
/// where that ends.
///
/// It is fed what happens and asked for the offset at a time. It reads no
/// clock and knows no view. Times are in nanoseconds on the presentation
/// clock.
package struct ScrollEngine: Equatable, Sendable {
    package enum Phase: Equatable, Sendable {
        case resting(Double)
        /// A finger holds the content. `travel` is where it would be with no
        /// resistance past the edges.
        case tracking(travel: Double)
        case moving(ScrollPath, began: UInt64)
    }

    package private(set) var limits: ScrollLimits
    package private(set) var phase: Phase
    /// The feel of the device that moved the content last.
    package private(set) var feel = ScrollFeel.trackpad

    package init(limits: ScrollLimits, offset: Double = 0) {
        self.limits = limits
        phase = .resting(limits.clamp(offset))
    }

    package var isMoving: Bool {
        if case .moving = phase { true } else { false }
    }

    package var path: (path: ScrollPath, began: UInt64)? {
        guard case .moving(let path, let began) = phase else { return nil }
        return (path, began)
    }

    package func offset(at time: UInt64) -> Double {
        switch phase {
        case .resting(let offset): offset
        case .tracking(let travel): resisted(travel)
        case .moving(let path, let began): path.position(at: Self.seconds(from: began, to: time))
        }
    }

    /// Whether a motion has come to rest by `time`. Without one, it has.
    package func hasEnded(by time: UInt64) -> Bool {
        guard case .moving(let path, let began) = phase else { return true }
        return Self.seconds(from: began, to: time) >= path.duration
    }

    /// Points per second. A finger's speed is its device's to measure, so
    /// tracking reports none.
    package func velocity(at time: UInt64) -> Double {
        guard case .moving(let path, let began) = phase else { return 0 }
        return path.velocity(at: Self.seconds(from: began, to: time))
    }

    static func seconds(from began: UInt64, to time: UInt64) -> Double {
        time > began ? Double(time - began) / 1_000_000_000 : 0
    }

    // MARK: Events

    /// Fingers take hold of the content at `offset`, where it is shown.
    package mutating func hold(at offset: Double, feel: ScrollFeel) {
        self.feel = feel
        phase = .tracking(travel: unresisted(offset))
    }

    /// The fingers moved the content by `distance`.
    package mutating func drag(by distance: Double) {
        guard case .tracking(let travel) = phase, distance.isFinite else { return }
        phase = .tracking(
            travel: limits.isElastic ? travel + distance : limits.clamp(travel + distance))
    }

    /// Where a release at `velocity` would come to rest by itself.
    package func naturalEnd(from offset: Double, velocity: Double) -> Double {
        guard limits.overscroll(offset) == 0, abs(velocity) >= feel.minimumGlideSpeed else {
            return limits.clamp(offset)
        }
        return feel.glide(from: offset, velocity: velocity).end
    }

    /// The content is let go at `offset`, to rest at `target` or, with none,
    /// where it does by itself. `glides` is false for fingers that rested
    /// before they lifted.
    package mutating func release(
        at time: UInt64, from offset: Double, velocity: Double, glides: Bool = true,
        target: Double? = nil
    ) {
        let velocity = velocity.isFinite ? velocity : 0
        let past = limits.overscroll(offset)
        if past != 0 {
            let edge = limits.clamp(target ?? offset)
            phase = .moving(
                ScrollPath(
                    ScrollPath.settling(
                        to: edge, displacement: offset - edge,
                        push: velocity * feel.releaseVelocity, rate: feel.returnRate)),
                began: time)
            return
        }
        let moves = glides && abs(velocity) >= feel.minimumGlideSpeed
        if let target {
            let target = limits.clamp(target)
            guard target != offset else { return rest(at: offset) }
            if moves, let glide = feel.glide(from: offset, velocity: velocity, to: target) {
                phase = .moving(ScrollPath(glide), began: time)
            } else {
                step(to: target, at: time, from: offset, velocity: moves ? velocity : 0)
            }
            return
        }
        guard moves else { return rest(at: offset) }
        phase = .moving(
            bounded(feel.glide(from: offset, velocity: velocity)), began: time)
    }

    /// Ease to `target` with the velocity the content has.
    package mutating func step(
        to target: Double, at time: UInt64, from offset: Double, velocity: Double
    ) {
        let target = limits.clamp(target)
        let displacement = offset - target
        guard displacement != 0 else { return rest(at: target) }
        // Fast enough that the speed it has never carries it past the target.
        let toward = displacement > 0 ? -velocity : velocity
        let rate = max(Self.stepRate, toward / abs(displacement))
        phase = .moving(
            ScrollPath(
                ScrollPath.settling(
                    to: target, displacement: displacement,
                    push: velocity + rate * displacement, rate: rate)),
            began: time)
    }

    /// An animated step has covered all but a hundredth of its way in 0.35
    /// seconds.
    private static let stepRate = 19.0

    /// Start a motion over at `time`, once its first frame gives it one.
    package mutating func begin(at time: UInt64) {
        guard case .moving(let path, _) = phase else { return }
        phase = .moving(path, began: time)
    }

    /// Content that ran out of prepared rows stood still at one end of
    /// `prepared` until `time`. Let it go on from there, as fast as it was,
    /// instead of leaping to where it would have been.
    package mutating func resume(holding prepared: ClosedRange<Double>, until time: UInt64) {
        guard case .moving(let path, let began) = phase, time > began else { return }
        let reached = path.position(at: Self.seconds(from: began, to: time))
        guard !prepared.contains(reached) else { return }
        let edge = min(max(reached, prepared.lowerBound), prepared.upperBound)
        guard let held = path.time(passing: edge) else { return }
        phase = .moving(path, began: time - min(time, UInt64(held * 1_000_000_000)))
    }

    package mutating func rest(at offset: Double) {
        phase = .resting(limits.clamp(offset))
    }

    /// Take new limits. What rests stays inside them, a finger keeps its hold,
    /// and a motion goes on from where it is at `time`.
    package mutating func setLimits(_ limits: ScrollLimits, at time: UInt64) {
        guard limits != self.limits else { return }
        switch phase {
        case .resting(let offset):
            self.limits = limits
            rest(at: offset)
        case .tracking(let travel):
            let offset = resisted(travel)
            self.limits = limits
            phase = .tracking(
                travel: unresisted(limits.isElastic ? offset : limits.clamp(offset)))
        case .moving(let path, let began):
            let ends = self.limits
            self.limits = limits
            // Longer content far ahead changes nothing about this motion.
            guard
                ends.low != limits.low || ends.high != limits.high
                    || ends.isElastic != limits.isElastic
            else { return }
            let elapsed = Self.seconds(from: began, to: time)
            let offset = path.position(at: elapsed)
            guard path.duration > elapsed else { return rest(at: offset) }
            resume(path, at: max(time, began), after: elapsed, from: offset)
        }
    }

    /// The document moved under the content by `distance`, as when rows above
    /// it are measured: everything the engine holds moves along, inside the
    /// new `limits`.
    package mutating func shift(
        by distance: Double, into limits: ScrollLimits, at time: UInt64
    ) {
        self.limits = limits
        switch phase {
        case .resting(let offset):
            rest(at: offset + distance)
        case .tracking(let travel):
            phase = .tracking(travel: travel + distance)
        case .moving(let path, let began):
            let elapsed = Self.seconds(from: began, to: time)
            resume(
                path, at: max(time, began), after: elapsed,
                from: path.position(at: elapsed) + distance, shifted: distance)
        }
    }

    /// Go on with `path`, which has run for `elapsed` seconds, from `offset`.
    private mutating func resume(
        _ path: ScrollPath, at time: UInt64, after elapsed: Double, from offset: Double,
        shifted distance: Double = 0
    ) {
        let velocity = path.velocity(at: elapsed)
        if limits.overscroll(offset) != 0 {
            guard limits.isElastic else { return rest(at: offset) }
            let edge = limits.clamp(offset)
            phase = .moving(
                ScrollPath(
                    ScrollPath.settling(
                        to: edge, displacement: offset - edge,
                        push: velocity + feel.bounceRate * (offset - edge), rate: feel.bounceRate)),
                began: time)
            return
        }
        guard elapsed < path.first.duration else { return rest(at: offset) }
        // What is left of a glide is a glide of the same kind, so it goes on
        // exactly, whatever chose its resting offset.
        var glide = path.first
        switch glide.curve {
        case .exponential(_, let whole, let rate):
            glide.curve = .exponential(
                from: offset, distance: whole * exp(-rate * elapsed), rate: rate)
        case .quartic(_, let whole, let duration):
            let left = 1 - elapsed / duration
            glide.curve = .quartic(
                from: offset, distance: whole * left * left * left * left,
                duration: duration * left)
        case .settle:
            step(to: path.end + distance, at: time, from: offset, velocity: velocity)
            return
        }
        glide.duration -= elapsed
        glide.end += distance
        phase = .moving(bounded(glide), began: time)
    }

    /// `glide` with what happens at the edge it meets, if it meets one.
    private func bounded(_ glide: ScrollPath.Stretch) -> ScrollPath {
        let edge = limits.clamp(glide.end)
        guard edge != glide.end, let time = glide.curve.time(reaching: edge) else {
            return ScrollPath(glide)
        }
        let arrived = ScrollPath.Stretch(curve: glide.curve, duration: time, end: edge)
        guard limits.isElastic else { return ScrollPath(arrived) }
        return ScrollPath(
            arrived,
            then: ScrollPath.settling(
                to: edge, displacement: 0,
                push: glide.curve.velocity(at: time) * feel.edgeVelocity, rate: feel.bounceRate))
    }

    // MARK: Resistance

    /// Where content lies for a finger that moved it to `travel`. Past an edge
    /// it follows ever less and never by a whole viewport.
    private func resisted(_ travel: Double) -> Double {
        let past = limits.overscroll(travel)
        guard past != 0 else { return travel }
        guard limits.isElastic else { return limits.clamp(travel) }
        let shown =
            limits.viewport * (1 - 1 / (abs(past) * feel.resistance / limits.viewport + 1))
        return limits.clamp(travel) + (past < 0 ? -shown : shown)
    }

    /// The travel that shows content at `offset`.
    private func unresisted(_ offset: Double) -> Double {
        let past = limits.overscroll(offset)
        guard past != 0 else { return offset }
        guard limits.isElastic else { return limits.clamp(offset) }
        let shown = min(abs(past), limits.viewport * 0.99)
        let travel =
            limits.viewport / feel.resistance * (1 / (1 - shown / limits.viewport) - 1)
        return limits.clamp(offset) + (past < 0 ? -travel : travel)
    }
}

/// When a press becomes a scroll.
package enum ScrollDragStart {
    /// A finger scrolls from the first sample further than this from where it
    /// landed. What it moved until then is not made up for, so content starts
    /// without a jump.
    package static let distance = 10.0
}

/// The speed fingers leave content with, from the samples before they lifted.
///
/// The newest movement is left out, as `UIScrollView` does: fingers slow as
/// they leave the glass, and it says more about the lift than the flick.
package struct ScrollVelocityTracker: Equatable, Sendable {
    private struct Sample: Equatable {
        var time: UInt64
        var travel: Double
    }
    private var samples: [Sample] = []

    /// The movement left out, and how much before it counts: one and two
    /// samples of a 60 Hz touch screen.
    private static let newest = 1.0 / 60
    private static let window = 2.0 / 60

    package init() {}

    package mutating func reset() { samples.removeAll(keepingCapacity: true) }

    package mutating func move(by distance: Double, at time: UInt64) {
        guard distance.isFinite else { return }
        guard let last = samples.last else {
            samples.append(Sample(time: time, travel: 0))
            return
        }
        if time <= last.time {
            samples[samples.count - 1].travel += distance
            return
        }
        samples.append(Sample(time: time, travel: last.travel + distance))
        // Keep one sample from before the window to measure into it.
        while samples.count > 2, seconds(samples[1].time, time) > Self.newest + Self.window {
            samples.removeFirst()
        }
    }

    /// Points per second.
    package var velocity: Double {
        guard let first = samples.first, let last = samples.last, last.time > first.time else {
            return 0
        }
        let span = seconds(first.time, last.time)
        let end = span > Self.newest ? span - Self.newest : span
        let start = max(0, end - Self.window)
        return (travel(at: end) - travel(at: start)) / (end - start)
    }

    /// Whether the fingers lay still before `time`.
    package func rested(until time: UInt64) -> Bool {
        guard let last = samples.last else { return true }
        return time > last.time && seconds(last.time, time) > 0.1
    }

    private func seconds(_ start: UInt64, _ end: UInt64) -> Double {
        Double(end - start) / 1_000_000_000
    }

    /// The travel `elapsed` seconds after the first sample.
    private func travel(at elapsed: Double) -> Double {
        let start = samples[0].time
        guard let next = samples.firstIndex(where: { seconds(start, $0.time) >= elapsed }) else {
            return samples[samples.count - 1].travel
        }
        guard next > 0 else { return samples[0].travel }
        let low = samples[next - 1]
        let high = samples[next]
        let share = (elapsed - seconds(start, low.time)) / seconds(low.time, high.time)
        return low.travel + (high.travel - low.travel) * share
    }
}
