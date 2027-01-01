@testable import BitmeadowUI

extension View {
    /// Make layout compute this view's answers again without an edit.
    func evictLayoutCache() {
        if let layoutAttachment { layoutAttachment.store.invalidate(layoutAttachment.slot) }
    }
}

extension LayoutChanges {
    func forEach(_ body: (View, View?, LayoutFrame) -> Void) {
        for i in entries.indices {
            let change = store.delivery(entries[i].node)
            let frame = change.frame
            body(
                store.view(entries[i].node).view,
                change.parent < 0 ? nil : store.view(change.parent).view,
                LayoutFrame(
                    x: frame.x, y: frame.y,
                    size: LayoutSize(width: frame.width, height: frame.height)))
        }
    }
}

extension Metrics: Equatable {
    var firstBaseline: Double? { first.optional }
    var lastBaseline: Double? { last.optional }

    public static func == (a: Metrics, b: Metrics) -> Bool {
        a.size == b.size && a.first.matches(b.first) && a.last.matches(b.last)
    }
}

func == (a: Extent, b: LayoutSize) -> Bool { a.width == b.width && a.height == b.height }
func == (a: Extent, b: LayoutSize?) -> Bool { b.map { a == $0 } ?? false }
