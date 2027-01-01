/// Geometry is immutable. One replaceable drawing retains only the latest
/// foreground and graphics state, validated by GraphicsContext on every use.
@MainActor
final class LabelParagraph {
    let layout: TextLayout
    var glyphs: GraphicsContext.Visual<GraphicsContext.GlyphInputs>?

    init(_ layout: TextLayout) { self.layout = layout }

    /// The advance of the first line, without trailing whitespace.
    var lineWidth: Double { layout.lines.first?.frame.size.width ?? 0 }

    /// Draw at the layout's own size, so that nothing stretches the glyphs.
    /// Only the drawing at the origin is retained for other labels.
    func draw(in context: GraphicsContext, color: Color, at x: Double = 0) {
        guard !layout.isEmpty else { return }
        let rect = Rect(origin: Point(x: x, y: 0), size: layout.usedRect.size)
        if x == 0 {
            context.drawPlain(layout, in: rect, color: color, retaining: &glyphs)
        } else {
            // A placed line starts on a whole pixel, as its anchored ink does.
            let snaps = context.snapsToPixels
            context.snapsToPixels = true
            defer { context.snapsToPixels = snaps }
            var moved: GraphicsContext.Visual<GraphicsContext.GlyphInputs>?
            context.drawPlain(layout, in: rect, color: color, retaining: &moved)
        }
    }
}

/// Short plain labels in one UI context can share the shaped paragraph
/// and its drawing. Keep frequently reused layouts when a label cycles
/// through values among many stationary labels. No editor text enters it.
@MainActor
struct LabelLayouts {
    struct Key: Hashable {
        let text: String
        let font: Font
        let width: Double?
        let alignment: Label.Alignment
        let mode: LineBreakMode

        var isSmall: Bool {
            !text.isEmpty && text.utf8.count <= 64
                && (font.descriptor.familyName?.utf8.count ?? 0) <= 64
                && (width?.isFinite ?? true) && font.pointSize.isFinite
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            // Canonically equivalent strings can have different UTF-16
            // offsets. A layout carries the original string and ranges.
            lhs.text.utf8.elementsEqual(rhs.text.utf8) && lhs.font == rhs.font
                && lhs.width == rhs.width && lhs.alignment == rhs.alignment && lhs.mode == rhs.mode
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(text)
            hasher.combine(font.pointSize)
            hasher.combine(width)
        }
    }

    /// The ring links slots by index. A hit moves only links, never keys
    /// or paragraphs. The slot before the oldest is the newest.
    private struct Slot {
        let key: Key
        var paragraph: LabelParagraph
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
            oldest = 0
            generation = current
        }
        guard let index = indices[key] else { return nil }
        touch(index)
        return slots[index].paragraph
    }

    mutating func insert(_ paragraph: LabelParagraph, for key: Key) {
        if let index = indices[key] {
            slots[index].paragraph = paragraph
            touch(index)
            return
        }
        if slots.count < capacity {
            let index = slots.count
            indices[key] = index
            slots.append(Slot(key: key, paragraph: paragraph, previous: index, next: index))
            if index > 0 { appendNewest(index) }
        } else {
            let removed = slots[oldest]
            indices[removed.key] = nil
            indices[key] = oldest
            slots[oldest] = Slot(
                key: key, paragraph: paragraph, previous: removed.previous, next: removed.next)
            oldest = removed.next
        }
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
