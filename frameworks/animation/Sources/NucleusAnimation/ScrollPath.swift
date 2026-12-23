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

/// How scrolled content moves by itself along one axis: a glide, the return
/// from past an edge, or a glide that meets an edge and returns from it.
///
/// Its position at any time follows from its values alone, so the UI and the
/// renderer evaluate one path at their own times and agree.
package struct ScrollPath: Equatable, Sendable {
    /// The motion of one stretch, `t` seconds after it starts.
    package enum Curve: Equatable, Sendable {
        /// Speed falls by a constant share of itself, as a touch glides.
        case exponential(from: Double, distance: Double, rate: Double)
        /// Speed falls to zero with the cube of the time left, as a trackpad
        /// glides on macOS.
        case quartic(from: Double, distance: Double, duration: Double)
        /// `target + (displacement + push × t) × e^(−rate × t)`: closes in on
        /// `target` and never crosses it unless pushed toward it harder than
        /// `rate × displacement`.
        case settle(target: Double, displacement: Double, push: Double, rate: Double)

        func position(at t: Double) -> Double {
            switch self {
            case .exponential(let from, let distance, let rate):
                return from + distance * (1 - exp(-rate * t))
            case .quartic(let from, let distance, let duration):
                let left = max(0, 1 - t / duration)
                return from + distance * (1 - left * left * left * left)
            case .settle(let target, let displacement, let push, let rate):
                return target + (displacement + push * t) * exp(-rate * t)
            }
        }

        func velocity(at t: Double) -> Double {
            switch self {
            case .exponential(_, let distance, let rate):
                return distance * rate * exp(-rate * t)
            case .quartic(_, let distance, let duration):
                let left = max(0, 1 - t / duration)
                return 4 * distance / duration * left * left * left
            case .settle(_, let displacement, let push, let rate):
                return (push - rate * (displacement + push * t)) * exp(-rate * t)
            }
        }

        /// When this curve reaches `position`, or nil if it never does.
        func time(reaching position: Double) -> Double? {
            switch self {
            case .exponential(let from, let distance, let rate):
                let left = 1 - (position - from) / distance
                return left > 0 && left <= 1 ? -log(left) / rate : nil
            case .quartic(let from, let distance, let duration):
                let left = 1 - (position - from) / distance
                return left >= 0 && left <= 1
                    ? duration * (1 - left.squareRoot().squareRoot()) : nil
            case .settle:
                return nil
            }
        }
    }

    package struct Stretch: Equatable, Sendable {
        package var curve: Curve
        package var duration: Double
        /// Where the content is once `duration` has passed.
        package var end: Double
    }

    package private(set) var first: Stretch
    package private(set) var second: Stretch?

    package init(_ first: Stretch, then second: Stretch? = nil) {
        self.first = first
        self.second = second
    }

    /// Seconds until the content rests.
    package var duration: Double { first.duration + (second?.duration ?? 0) }

    /// Where the content comes to rest.
    package var end: Double { second?.end ?? first.end }

    package func position(at time: Double) -> Double {
        let t = max(0, time)
        if t < first.duration { return first.curve.position(at: t) }
        guard let second else { return first.end }
        let rest = t - first.duration
        return rest < second.duration ? second.curve.position(at: rest) : second.end
    }

    /// Points per second.
    package func velocity(at time: Double) -> Double {
        let t = max(0, time)
        if t < first.duration { return first.curve.velocity(at: t) }
        guard let second, t < duration else { return 0 }
        return second.curve.velocity(at: t - first.duration)
    }

    /// When the content, on its way from where it is after `elapsed` seconds to
    /// where it rests, reaches `position`, or nil if it never does.
    package func time(passing position: Double, after elapsed: Double = 0) -> Double? {
        let rises = position >= self.position(at: elapsed)
        func passed(_ time: Double) -> Bool {
            let shown = self.position(at: time)
            return rises ? shown >= position : shown <= position
        }
        var low = max(0, elapsed)
        var high = duration
        guard high > low, passed(high) else { return passed(low) ? low : nil }
        while high - low > 1e-6 {
            let middle = (low + high) / 2
            if passed(middle) { high = middle } else { low = middle }
        }
        return high
    }

    /// The return to `target`, over once it stays within a quarter of a point.
    static func settling(
        to target: Double, displacement: Double, push: Double, rate: Double
    ) -> Stretch {
        let rest = 0.25
        func far(_ t: Double) -> Bool { abs((displacement + push * t) * exp(-rate * t)) > rest }
        // The distance only falls from its last turning point on.
        var low = push == 0 ? 0 : max(0, 1 / rate - displacement / push)
        guard far(low) else {
            // Within reach already, or arriving at it on the way there.
            return Stretch(
                curve: .settle(target: target, displacement: displacement, push: push, rate: rate),
                duration: low, end: target)
        }
        var high = low + 1 / rate
        while far(high) { high += 1 / rate }
        while high - low > 1e-4 {
            let middle = (low + high) / 2
            if far(middle) { low = middle } else { high = middle }
        }
        return Stretch(
            curve: .settle(target: target, displacement: displacement, push: push, rate: rate),
            duration: high, end: target)
    }
}

/// A scroll in motion as the renderer shows it between UI frames: a path, how
/// much of it has content to show, and what the animated property makes of it.
package struct ScrollTrack: Equatable, Sendable {
    /// One corner of a piecewise linear function of the scroll offset.
    package struct Knot: Equatable, Sendable {
        package var offset: Double
        package var value: Double
        package init(offset: Double, value: Double) {
            self.offset = offset
            self.value = value
        }
    }

    /// What says where the content is.
    package enum Source: Equatable, Sendable {
        case path(ScrollPath)
        /// One axis of a scroll that input moves without the UI. A session
        /// keeps presentation time itself, so its track begins at zero.
        /// `shift` is how far the document had moved under it.
        case session(any ScrollOffsetSource, vertical: Bool, shift: Double)

        package static func == (one: Self, other: Self) -> Bool {
            switch (one, other) {
            case (.path(let one), .path(let other)): one == other
            case (
                .session(let one, let oneVertical, let oneShift),
                .session(let other, let otherVertical, let otherShift)
            ):
                one === other && oneVertical == otherVertical && oneShift == otherShift
            default: false
            }
        }
    }

    package var source: Source
    /// The offsets whose content is prepared. The content holds at the last
    /// one until the UI has prepared more.
    package var prepared: ClosedRange<Double>
    /// The property's value by offset, in ascending order, for a property
    /// that follows the scroll. Empty for the offset itself.
    package var knots: [Knot]

    package init(path: ScrollPath, prepared: ClosedRange<Double>, knots: [Knot] = []) {
        self.init(source: .path(path), prepared: prepared, knots: knots)
    }

    package init(source: Source, prepared: ClosedRange<Double>, knots: [Knot] = []) {
        self.source = source
        self.prepared = prepared
        self.knots = knots
    }

    /// Seconds from the beginning until the content rests: infinite while
    /// fingers hold it.
    package var duration: Double {
        switch source {
        case .path(let path): path.duration
        case .session(let session, _, _):
            session.end.map { Double($0) / 1_000_000_000 } ?? .infinity
        }
    }

    /// The offset shown `elapsed` seconds after the beginning.
    package func offset(at elapsed: Double) -> Double {
        let offset =
            switch source {
            case .path(let path): path.position(at: elapsed)
            case .session(let session, let vertical, let shift):
                session.offset(
                    vertical: vertical,
                    at: UInt64((max(0, elapsed) * 1_000_000_000).rounded()), shift: shift)
            }
        return min(max(offset, prepared.lowerBound), prepared.upperBound)
    }

    package func value(at elapsed: Double) -> Double {
        let offset = offset(at: elapsed)
        guard let first = knots.first, let last = knots.last else { return offset }
        guard offset > first.offset else { return first.value }
        guard offset < last.offset, let next = knots.firstIndex(where: { $0.offset > offset })
        else { return last.value }
        let low = knots[next - 1]
        let high = knots[next]
        return low.value
            + (high.value - low.value) * (offset - low.offset) / (high.offset - low.offset)
    }
}
