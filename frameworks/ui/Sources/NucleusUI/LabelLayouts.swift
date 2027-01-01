/// Geometry is immutable. One replaceable drawing retains only the latest
/// foreground and graphics state, validated by GraphicsContext on every use.
@MainActor
final class LabelParagraph {
    let layout: TextLayout
    var glyphs: GraphicsContext.Visual<GraphicsContext.GlyphInputs>?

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
        /// Whether a container cut or wrapped the line. The natural line
        /// is one layout, and a bounded line one for each way to cut it.
        let bounded: Bool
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
                && lhs.bounded == rhs.bounded && lhs.mode == rhs.mode
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(text)
            hasher.combine(font.pointSize)
            hasher.combine(bounded)
        }
    }

    /// A bounded line keeps its latest few layouts, newest first, so that
    /// a width moving back and forth over a break finds both sides.
    private static let layoutsKept = 4

    /// The ring links slots by index. A hit moves only links, never keys
    /// or paragraphs. The slot before the oldest is the newest.
    private struct Slot {
        let key: Key
        var paragraphs: [LabelParagraph]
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

    /// The natural line for `width == nil`, and otherwise the bounded
    /// line that a container `width` wide is given.
    mutating func find(_ key: Key, holding width: Double?, in system: TextSystem) -> LabelParagraph?
    {
        let current = system.layoutGeneration
        if current != generation {
            indices.removeAll()
            slots.removeAll()
            oldest = 0
            generation = current
        }
        guard let index = indices[key] else { return nil }
        let found: LabelParagraph?
        if let width {
            // The active paragraph already tested the proposed width.
            // History is a lookup of proven answers. Probing every old
            // cut would rebreak the same shape once per history entry.
            found = slots[index].paragraphs.first {
                $0.widths.contains(width) || $0.layout.widths?.contains(width) == true
            }
        } else {
            found = slots[index].paragraphs.first
        }
        if found != nil { touch(index) }
        return found
    }

    mutating func insert(_ paragraph: LabelParagraph, for key: Key) {
        if let index = indices[key] {
            if key.bounded {
                slots[index].paragraphs.insert(paragraph, at: 0)
                if slots[index].paragraphs.count > Self.layoutsKept {
                    slots[index].paragraphs.removeLast()
                }
            } else {
                slots[index].paragraphs = [paragraph]
            }
            touch(index)
            return
        }
        if slots.count < capacity {
            let index = slots.count
            indices[key] = index
            slots.append(Slot(key: key, paragraphs: [paragraph], previous: index, next: index))
            if index > 0 { appendNewest(index) }
        } else {
            let removed = slots[oldest]
            indices[removed.key] = nil
            indices[key] = oldest
            slots[oldest] = Slot(
                key: key, paragraphs: [paragraph], previous: removed.previous,
                next: removed.next)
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
