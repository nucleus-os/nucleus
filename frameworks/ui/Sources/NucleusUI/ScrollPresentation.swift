import NucleusGeometry

/// UI chooses the destination and owns the document. Sampling needs only
/// these values, never a borrow of the view or a call to its snap policy.
struct ScrollMotion: Sendable, Equatable {
    let id: UInt64
    let view: ViewID
    let attachment: UInt64
    let document: ViewID?
    let documentAttachment: UInt64?
    let start: Point
    let target: Point
    let duration: Double
}

/// A virtualized document can expose only the rows it has materialized.
/// Inset space outside the document is always safe to show.
struct ScrollCoverage: Sendable, Equatable {
    let snapshot: UInt64
    let top: Double
    let bottom: Double
}

/// A sampling grant lasts for one revision of the viewport. Movement
/// beyond coverage must wait for UI to prepare and publish new content.
struct ScrollPresentationIntent: Sendable, Equatable {
    let motion: ScrollMotion
    let geometryRevision: UInt64
    let offsetRevision: UInt64
    let viewport: Size
    let content: Size
    let minimum: Point
    let maximum: Point
    let axes: ScrollIndicators
    let coverage: ScrollCoverage

    enum Sample: Sendable, Equatable {
        case covered(Point)
        case requiresPreparation(Point)
    }

    struct Result: Sendable {
        let intent: ScrollPresentationIntent
        let progress: Double
        let sample: Sample
    }

    /// How much of the motion shows prepared content alone.
    var coveredProgress: Double {
        let start = motion.start.y
        let distance = motion.target.y - start
        let edge: Double
        if distance > 0 {
            guard coverage.bottom < content.height else { return 1 }
            edge = coverage.bottom - viewport.height
        } else {
            guard distance < 0, coverage.top > 0 else { return 1 }
            edge = coverage.top
        }
        return min(1, max(0, (edge - start) / distance))
    }

    func sample(progress: Double) -> Result? {
        guard (0...1).contains(progress) else { return nil }
        let start = motion.start
        let end = motion.target
        let offset = Point(
            x: axes.contains(.horizontal)
                ? min(maximum.x, max(minimum.x, start.x + (end.x - start.x) * progress))
                : minimum.x,
            y: axes.contains(.vertical)
                ? min(maximum.y, max(minimum.y, start.y + (end.y - start.y) * progress))
                : minimum.y)
        let covered =
            max(0, offset.y) >= coverage.top
            && min(content.height, offset.y + viewport.height) <= coverage.bottom
        return Result(
            intent: self, progress: progress,
            sample: covered ? .covered(offset) : .requiresPreparation(offset))
    }
}
