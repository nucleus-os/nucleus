/// A snapshot of immutable painting descriptions. The scene compiler edits
/// a page when the first layer starts or the last layer stops using a
/// painting. A frame can keep reading the old page until its lease ends.
///
/// Every frame reads and edits one. It is declared in the index's module
/// because the compiler specializes a `package` generic type only there.
package struct FramePaints: Sendable, ExpressibleByDictionaryLiteral {
    /// Count placements, so hiding one of two uses keeps the shared name.
    /// A retained plan owns only these numbers, never the registrations.
    package struct Membership: Sendable {
        fileprivate struct Use: Sendable {
            let handle: PaintContentHandle
            let count: Int
        }
        fileprivate var counts = LayerIndex<Use>()

        package init() {}

        package mutating func add(_ handle: UInt64) {
            counts[handle] = Use(
                handle: .init(raw: handle), count: (counts[handle]?.count ?? 0) + 1)
        }

        package mutating func remove(_ handle: UInt64) {
            let use = counts[handle]!
            counts[handle] = use.count > 1 ? Use(handle: use.handle, count: use.count - 1) : nil
        }
    }

    private var contents = LayerIndex<PaintContentStore.Registration>()
    private var membership: Membership?
    /// Only these require image, effect or color decisions at frame time.
    package private(set) var dynamic: [PaintContentHandle: PaintContentStore.Content] = [:]
    package var count: Int { membership?.counts.count ?? contents.count }

    /// Constrain every lookup, including enumeration of dynamic inputs.
    /// The compiled scene has already established that all names exist.
    package func restricted(to visible: Membership) -> Self {
        precondition(membership == nil)
        var result = self
        result.membership = visible
        // A small viewport need never scan a scene full of images.
        if dynamic.count > visible.counts.count {
            result.dynamic = [:]
            visible.counts.visit { use in
                if let content = dynamic[use.handle] { result.dynamic[use.handle] = content }
            }
        } else if !dynamic.isEmpty {
            result.dynamic = dynamic.filter { visible.counts[$0.key.raw] != nil }
        }
        return result
    }

    package init(dictionaryLiteral entries: (PaintContentHandle, PaintContentStore.Content)...) {
        for (handle, content) in entries { self[handle] = content }
    }

    package func registration(for handle: PaintContentHandle) -> PaintContentStore.Registration? {
        if let membership, membership.counts[handle.raw] == nil { return nil }
        return contents[handle.raw]
    }

    package subscript(handle: PaintContentHandle) -> PaintContentStore.Content? {
        get { registration(for: handle)?.content }
        set { bind(handle, to: newValue.map(PaintContentStore.Registration.init)) }
    }

    package mutating func bind(
        _ handle: PaintContentHandle, to registration: PaintContentStore.Registration?
    ) {
        if let membership { precondition(membership.counts[handle.raw] != nil) }
        contents[handle.raw] = registration
        if let content = registration?.content,
            content.needsExtendedRange || !content.imageDependencies.isEmpty
                || !content.effectHandles.isEmpty
        {
            dynamic[handle] = content
        } else if dynamic[handle] != nil {
            dynamic[handle] = nil
        }
    }
}
