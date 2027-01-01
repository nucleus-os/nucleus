/// A view whose items can far outnumber those on screen. The accessibility
/// tree describes the items around the viewport and the focused one, so its
/// cost follows the viewport rather than the collection, and describes any
/// other item when an assistive technology asks for it.
@MainActor
protocol AccessibilityCollection: View {
    var accessibilityItemCount: Int { get }
    /// The items every snapshot describes, in ascending order.
    var describedAccessibilityItems: [Int] { get }
    /// The selected items, in ascending order.
    var selectedAccessibilityItems: [Int] { get }
    func accessibilityItemID(at index: Int) -> AccessibilityID
    func accessibilityItemIndex(of id: AccessibilityID) -> Int?
    func accessibilityElement(at index: Int) -> AccessibilityVirtualElement
}

/// The semantic identity and current position of each item of a collection.
/// An item keeps its identity while it stays in the collection.
struct AccessibilityItemSlots {
    private var slots: [CollectionItemID: (id: AccessibilityID, index: Int)] = [:]

    @MainActor
    mutating func reconcile(_ items: [CollectionItem], in context: UIContext) {
        let old = slots
        slots = Dictionary(minimumCapacity: items.count)
        for (index, item) in items.enumerated() {
            slots[item.id] = (old[item.id]?.id ?? context.allocateAccessibilityID(), index)
        }
    }

    func id(of item: CollectionItemID) -> AccessibilityID {
        guard let slot = slots[item] else {
            preconditionFailure("every item of the current snapshot has an identity")
        }
        return slot.id
    }

    func index(of item: CollectionItemID) -> Int? { slots[item]?.index }

    func index(of id: AccessibilityID) -> Int? {
        slots.values.first { $0.id == id }?.index
    }

    /// `range`, and `focused` where it lies outside.
    func described(_ range: Range<Int>, focused: CollectionItemID?) -> [Int] {
        guard let focused = focused.flatMap({ index(of: $0) }), !range.contains(focused)
        else { return Array(range) }
        return focused < range.lowerBound ? [focused] + range : range + [focused]
    }

    func indexes(of items: Set<CollectionItemID>) -> [Int] {
        items.compactMap { index(of: $0) }.sorted()
    }
}
