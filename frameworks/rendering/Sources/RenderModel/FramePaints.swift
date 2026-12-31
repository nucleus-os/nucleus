/// A snapshot of immutable painting descriptions. The scene compiler edits
/// the layer counts on the same pages as the registrations. A frame can
/// keep reading the old page until its lease ends.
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

        /// True when these counts describe the uses the output omits.
        package let excluded: Bool
        package private(set) var placements: UInt64 = 0

        package init(excluded: Bool) { self.excluded = excluded }

        package mutating func add(_ handle: UInt64) {
            placements += 1
            counts[handle] = Use(
                handle: .init(raw: handle), count: (counts[handle]?.count ?? 0) + 1)
        }

        package mutating func remove(_ handle: UInt64) {
            placements -= 1
            let use = counts[handle]!
            counts[handle] = use.count > 1 ? Use(handle: use.handle, count: use.count - 1) : nil
        }
    }

    private struct Binding: Sendable {
        let registration: PaintContentStore.Registration?
        var uses: Int
    }
    private var contents = LayerIndex<Binding>()
    // A missing registration still has uses. Keep compilation incomplete
    // until the last layer naming it goes away.
    private var missing = 0
    package var complete: Bool { missing == 0 }
    private var membership: Membership?
    /// Only these require image, effect or color decisions at frame time.
    package private(set) var dynamic: [PaintContentHandle: PaintContentStore.Content] = [:]
    /// Counting distinct visible names visits each distinct exclusion once.
    package var count: Int {
        guard let membership else { return contents.count - missing }
        guard membership.excluded else { return membership.counts.count }
        var count = contents.count
        membership.counts.visit { use in
            if contents[use.handle.raw]?.uses == use.count { count -= 1 }
        }
        return count
    }

    package mutating func addUse(
        _ handle: PaintContentHandle, resolve: () -> PaintContentStore.Registration?
    ) {
        if var held = contents[handle.raw] {
            held.uses += 1
            contents[handle.raw] = held
        } else if let registration = resolve() {
            bind(handle, to: registration)
        } else {
            contents[handle.raw] = Binding(registration: nil, uses: 1)
            missing += 1
        }
    }

    package mutating func removeUse(_ handle: PaintContentHandle) {
        var held = contents[handle.raw]!
        held.uses -= 1
        if held.uses == 0 {
            if held.registration == nil { missing -= 1 }
            bind(handle, to: nil)
        } else {
            contents[handle.raw] = held
        }
    }

    /// Constrain every lookup, including enumeration of dynamic inputs.
    /// The compiled scene has already established that all names exist.
    package func restricted(to selection: Membership) -> Self {
        precondition(membership == nil)
        var result = self
        result.membership = selection
        // A small viewport need never scan a scene full of images.
        if !selection.excluded, dynamic.count > selection.counts.count {
            result.dynamic = [:]
            selection.counts.visit { use in
                if let content = dynamic[use.handle] { result.dynamic[use.handle] = content }
            }
        } else if !dynamic.isEmpty {
            result.dynamic = dynamic.filter { result.registration(for: $0.key) != nil }
        }
        return result
    }

    package init(dictionaryLiteral entries: (PaintContentHandle, PaintContentStore.Content)...) {
        for (handle, content) in entries { self[handle] = content }
    }

    package func registration(for handle: PaintContentHandle) -> PaintContentStore.Registration? {
        guard let entry = contents[handle.raw] else { return nil }
        if let membership {
            let count = membership.counts[handle.raw]?.count ?? 0
            if membership.excluded ? count >= entry.uses : count == 0 { return nil }
        }
        return entry.registration
    }

    package subscript(handle: PaintContentHandle) -> PaintContentStore.Content? {
        get { registration(for: handle)?.content }
        set { bind(handle, to: newValue.map(PaintContentStore.Registration.init)) }
    }

    package mutating func bind(
        _ handle: PaintContentHandle, to registration: PaintContentStore.Registration?
    ) {
        let uses: Int
        if membership != nil {
            // A per-frame override retains the same number of placements.
            precondition(self.registration(for: handle) != nil)
            uses = contents[handle.raw]!.uses
        } else {
            uses = 1
        }
        contents[handle.raw] = registration.map { Binding(registration: $0, uses: uses) }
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
