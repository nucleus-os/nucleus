package import NucleusGraphics

/// How an operation's image lies over the output. Cutting the operation into
/// pieces leaves this alone, so a piece samples what the whole would there.
package struct SourceMapping: Equatable, Sendable {
    /// In the stored image's own pixels; nil for all of the image. An empty
    /// one shows nothing.
    package let source: PlanRect?
    /// Where `source` lies once upright, whatever part of that shows.
    package let destination: PlanRect
    /// What the client did to the picture it stored; drawing undoes it.
    package let transform: BufferTransform

    package init(source: PlanRect?, destination: PlanRect, transform: BufferTransform = .none) {
        self.source = source
        self.destination = destination
        self.transform = transform
    }

    /// What to add to an output pixel for the image's own pixel there. Nil
    /// where showing the image filters or turns it, or takes its size. Float
    /// error counts too: the pieces of an edge just past a pixel's hold that
    /// pixel, for which the source has none.
    package var translation: (x: Int32, y: Int32)? {
        guard transform == .none, let from = source?.exactPixels, let to = destination.exactPixels,
            from.width == to.width, from.height == to.height,
            let x = Int32(exactly: Int64(from.x) - Int64(to.x)),
            let y = Int32(exactly: Int64(from.y) - Int64(to.y))
        else { return nil }
        return (x, y)
    }
}

extension TextureQuad {
    package var mapping: SourceMapping {
        SourceMapping(
            source: src, destination: unclippedPaintDestination ?? dst, transform: transform)
    }
}

extension ShadowQuad {
    package var mapping: SourceMapping { SourceMapping(source: src, destination: dst) }
}
