/// The two newest attachments of one surface. Only identity tokens and
/// damage survive, never a chain of images, client resources or jobs.
package struct WaylandShmUpdate {
    /// The identity of one attachment's image.
    package final class Generation {}
    let generation = Generation()
    private let previous: Generation?
    private let older: Generation?
    let metadata: WaylandShmMetadata
    private let rows: [Range<Int>]?
    private let previousRows: [Range<Int>]?

    package init(
        metadata: WaylandShmMetadata, rows: [Range<Int>], after predecessor: Self?
    ) {
        self.metadata = metadata
        let sameLayout = predecessor?.metadata == metadata ? predecessor : nil
        previous = sameLayout?.generation
        older = sameLayout?.previous
        previousRows = sameLayout?.rows
        self.rows = Self.normalized(rows, metadata)
    }

    /// A retired destination usually trails the new attachment by two
    /// generations. Repair both changes directly from the latest buffer.
    /// An unrecognized, overwritten or incomplete slot needs a full read.
    func repair(since base: Generation?) -> [Range<Int>]? {
        guard let base, let rows else { return nil }
        if base === previous { return rows }
        guard base === older, let previousRows else { return nil }
        return Self.normalized(previousRows + rows, metadata)
    }

    private static func normalized(
        _ rows: [Range<Int>], _ metadata: WaylandShmMetadata
    ) -> [Range<Int>]? {
        guard !rows.isEmpty, rows.count <= 32 else { return nil }
        var bands: [Range<Int>] = []
        var count = 0
        for range in rows.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= metadata.height
            else { return nil }
            if let last = bands.last, last.upperBound >= range.lowerBound {
                let end = max(last.upperBound, range.upperBound)
                bands[bands.count - 1] = last.lowerBound..<end
                count += end - last.upperBound
            } else {
                bands.append(range)
                count += range.count
            }
        }
        // One contiguous transfer per band. Padded layouts need one
        // transfer per row to avoid reading client padding.
        guard count < metadata.height,
            metadata.stride == metadata.width * 4 || count <= 64
        else { return nil }
        return bands
    }
}
