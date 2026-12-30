/// Geometry is immutable. One replaceable drawing retains only the latest
/// foreground and graphics state, validated by GraphicsContext on every use.
@MainActor
final class LabelParagraph {
    let layout: TextLayout
    var glyphs: GraphicsContext.Visual<GraphicsContext.GlyphInputs>?

    init(_ layout: TextLayout) { self.layout = layout }
}

/// Short plain labels in one UI context can share the shaped paragraph
/// and its drawing. Keep a fixed ring so a stream of new strings neither
/// grows a history nor moves entries on hits. No editor text enters it.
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

    private let capacity: Int
    private var entries: [Key: LabelParagraph] = [:]
    private var order: [Key] = []
    private var oldest = 0
    private var generation: TextSystem.LayoutGeneration?

    init(capacity: Int = 4096) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    mutating func find(_ key: Key, in system: TextSystem) -> LabelParagraph? {
        let current = system.layoutGeneration
        if current != generation {
            entries.removeAll()
            order.removeAll()
            oldest = 0
            generation = current
        }
        return entries[key]
    }

    mutating func insert(_ paragraph: LabelParagraph, for key: Key) {
        if entries.updateValue(paragraph, forKey: key) != nil { return }
        if order.count < capacity {
            order.append(key)
        } else {
            entries[order[oldest]] = nil
            order[oldest] = key
            oldest = (oldest + 1) % capacity
        }
    }
}
