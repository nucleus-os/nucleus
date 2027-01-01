/// Geometry is immutable. Only a plain label can reuse the drawing.
@MainActor
final class LabelParagraph {
    let layout: TextLayout
    /// A hint only. A live label can outlast its slot or the entire ring.
    fileprivate var slot: Int?
    private var plain: (color: Color, key: PaintAppearance)?

    func appearance(color: Color, anchoring: PaintRecording.Anchoring) -> PaintAppearance? {
        if let plain, plain.color == color, plain.key.recording.anchoring == anchoring {
            return plain.key
        }
        guard let size = layout.storage?.inkExtent,
            var drawing = PaintRecording.plainLabel(layout, color: color)
        else { return nil }
        drawing.anchoring = anchoring
        let key = PaintAppearance(drawing, width: Float(size.width), height: Float(size.height))
        plain = (color, key)
        return key
    }

    /// The container widths known to give this layout: the ones its
    /// backend reported and the whole widths asked since, as one run. A
    /// layout that spans none holds for the width it was made for alone.
    private(set) var widths: Range<Double>
    /// The whole width last asked that breaks the text differently.
    private var refused: Double?

    init(_ layout: TextLayout) {
        self.layout = layout
        let made = layout.containerWidth ?? 0
        widths = layout.widths ?? made..<made.nextUp
    }

    /// The advance of the first line, without trailing whitespace.
    var lineWidth: Double { layout.lines.first?.frame.size.width ?? 0 }

    /// Whether a container `width` wide is given this layout. A width not
    /// yet known asks the backend once for its whole points, which breaks
    /// the shaped text again. Every label that shares the paragraph shares
    /// the answer.
    func holds(_ width: Double, in system: TextSystem) -> Bool {
        if widths.contains(width) { return true }
        let whole = width.rounded(.down)
        guard whole != refused else { return false }
        guard layout.holds(containerWidth: whole, in: system) else {
            refused = whole
            return false
        }
        if whole == widths.upperBound {
            widths = widths.lowerBound..<(whole + 1)
        } else if whole + 1 == widths.lowerBound {
            widths = whole..<widths.upperBound
        } else {
            widths = whole..<(whole + 1)
        }
        return true
    }

    /// Draw at the layout's own size, so that nothing stretches the glyphs.
    /// Only the drawing at the origin is retained for other labels.
    func draw(in context: GraphicsContext, color: Color, at x: Double = 0) {
        guard !layout.isEmpty else { return }
        let rect = Rect(origin: Point(x: x, y: 0), size: layout.usedRect.size)
        context.fillColor = color
        let snaps = context.snapsToPixels
        if x != 0 { context.snapsToPixels = true }
        defer { context.snapsToPixels = snaps }
        context.draw(layout, overridingForeground: true, in: rect)
    }
}

/// Short plain single-line labels in one UI context can share the shaped
/// paragraph and its drawing. Keep frequently reused layouts when a label
/// cycles through values among many stationary labels. No editor text
/// enters it. Every such line is laid out from its leading edge, so the
/// alignment of a label is no part of what it shares.
@MainActor
struct LabelLayouts {
    struct Key: Hashable {
        let text: String
        let font: Font
        let mode: LineBreakMode

        var isSmall: Bool {
            !text.isEmpty && text.utf8.count <= 64
                && (font.descriptor.familyName?.utf8.count ?? 0) <= 64
                && font.pointSize.isFinite
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            // Canonically equivalent strings can have different UTF-16
            // offsets. A layout carries the original string and ranges.
            lhs.text.utf8.elementsEqual(rhs.text.utf8) && lhs.font == rhs.font
                && lhs.mode == rhs.mode
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(text)
            hasher.combine(font.pointSize)
            hasher.combine(mode)
        }
    }

    /// A line can use spare history for reversals. Cap its share
    /// separately, so a single miss searches at most eight past cuts.
    private static let cutsPerLine = 8
    private var cutCount = 0
    private var full: Bool { slots.count + cutCount >= 4 * capacity }

    /// The ring links slots by index. A hit moves only links, never keys
    /// or paragraphs. The slot before the oldest is the newest.
    private struct Slot {
        let key: Key
        let natural: LabelParagraph
        var cuts: [LabelParagraph] = []
        var previous: Int
        var next: Int
    }

    private let capacity: Int
    private var indices: [Key: Int] = [:]
    private var slots: [Slot] = []
    private var oldest = 0
    private var generation: TextSystem.LayoutGeneration?

    init(capacity: Int = 4096) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    mutating func find(_ key: Key, in system: TextSystem) -> LabelParagraph? {
        let current = system.layoutGeneration
        if current != generation {
            indices.removeAll()
            slots.removeAll()
            cutCount = 0
            oldest = 0
            generation = current
        }
        guard let index = indices[key] else { return nil }
        touch(index)
        return slots[index].natural
    }

    /// Keep only proven widths. Probing every older cut would rebreak
    /// the same shape once per history entry.
    mutating func cut(of line: LabelParagraph, at width: Double) -> LabelParagraph? {
        guard let i = line.slot, i < slots.count, slots[i].natural === line else { return nil }
        touch(i)
        return slots[i].cuts.first {
            $0.widths.contains(width) || $0.layout.widths?.contains(width) == true
        }
    }

    mutating func remember(_ cut: LabelParagraph, of line: LabelParagraph) {
        guard let i = line.slot, i < slots.count, slots[i].natural === line else { return }
        if slots[i].cuts.count == Self.cutsPerLine || (full && oldest == i) {
            slots[i].cuts.removeLast()
        } else {
            if full { evictOldest() }
            cutCount += 1
        }
        // Eviction may have moved this line.
        slots[line.slot!].cuts.insert(cut, at: 0)
    }

    mutating func insert(_ paragraph: LabelParagraph, for key: Key) {
        if slots.count == capacity || full { evictOldest() }
        let index = slots.count
        paragraph.slot = index
        indices[key] = index
        slots.append(Slot(key: key, natural: paragraph, previous: index, next: index))
        if index > 0 { appendNewest(index) }
    }

    /// Unlink the whole line and fill its vacancy with the last slot.
    /// A live view can keep a removed line but cannot use its old index.
    private mutating func evictOldest() {
        let hole = oldest
        let removed = slots[hole]
        removed.natural.slot = nil
        indices[removed.key] = nil
        cutCount -= removed.cuts.count
        slots[removed.previous].next = removed.next
        slots[removed.next].previous = removed.previous
        oldest = removed.next
        let moved = slots.removeLast()
        guard hole < slots.count else { return }
        slots[hole] = moved
        indices[moved.key] = hole
        moved.natural.slot = hole
        if oldest == slots.count { oldest = hole }
        let previous = moved.previous == slots.count ? hole : moved.previous
        let next = moved.next == slots.count ? hole : moved.next
        slots[previous].next = hole
        slots[next].previous = hole
    }

    private mutating func touch(_ index: Int) {
        let next = slots[index].next
        if next == oldest { return }
        if index == oldest {
            oldest = next
            return
        }
        let previous = slots[index].previous
        slots[previous].next = next
        slots[next].previous = previous
        appendNewest(index)
    }

    private mutating func appendNewest(_ index: Int) {
        let newest = slots[oldest].previous
        slots[index].previous = newest
        slots[index].next = oldest
        slots[newest].next = index
        slots[oldest].previous = index
    }
}
