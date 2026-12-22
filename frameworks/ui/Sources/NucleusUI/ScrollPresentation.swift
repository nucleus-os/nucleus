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
    let rect: Rect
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
        func covered(
            from start: Double, to end: Double, viewport: Double, content: Double,
            prepared: PreparedSpan
        ) -> Double {
            let distance = end - start
            let edge: Double
            if distance > 0 {
                guard prepared.high < content else { return 1 }
                edge = prepared.high - viewport
            } else {
                guard distance < 0, prepared.low > 0 else { return 1 }
                edge = prepared.low
            }
            return min(1, max(0, (edge - start) / distance))
        }
        return min(
            covered(
                from: motion.start.x, to: motion.target.x, viewport: viewport.width,
                content: content.width, prepared: coverage.rect.horizontalSpan),
            covered(
                from: motion.start.y, to: motion.target.y, viewport: viewport.height,
                content: content.height, prepared: coverage.rect.verticalSpan))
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
        func covers(_ span: PreparedSpan, _ low: Double, _ extent: Double, _ limit: Double) -> Bool
        {
            max(0, low) >= span.low && min(limit, low + extent) <= span.high
        }
        let covered =
            covers(coverage.rect.verticalSpan, offset.y, viewport.height, content.height)
            && covers(coverage.rect.horizontalSpan, offset.x, viewport.width, content.width)
        return Result(
            intent: self, progress: progress,
            sample: covered ? .covered(offset) : .requiresPreparation(offset))
    }
}
