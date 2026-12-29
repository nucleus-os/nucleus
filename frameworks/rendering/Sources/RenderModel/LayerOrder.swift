/// A counted sequence of ordered IDs. Small groups use one array. Larger
/// groups split into bounded pages so an edit with a published reader
/// only writes the affected leaf and the path to it.
package struct LayerOrder: Sendable, Equatable, ExpressibleByArrayLiteral, Collection {
    private static let capacity = 32
    private var ids: [UInt64] = []
    private var pages: [LayerOrder] = []
    package private(set) var count = 0

    @MainActor
    func capture(in storage: SnapshotStorage, into keys: inout [SnapshotStorage.Key]) {
        if pages.isEmpty {
            storage.buffer(ids, page: true, into: &keys)
        } else {
            storage.buffer(pages, page: true, into: &keys) { children in
                for page in pages { page.capture(in: storage, into: &children) }
            }
        }
    }

    package init(arrayLiteral elements: UInt64...) {
        for id in elements { insert(id, at: count) }
    }

    package var startIndex: Int { 0 }
    package var endIndex: Int { count }
    package func index(after i: Int) -> Int { i + 1 }
    package subscript(index: Int) -> UInt64 {
        if pages.isEmpty { return ids[index] }
        let (page, offset) = locate(index)
        return pages[page][offset]
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.count == rhs.count && lhs.elementsEqual(rhs)
    }

    private func locate(_ index: Int) -> (Int, Int) {
        if index == count { return (pages.count - 1, pages[pages.count - 1].count) }
        var offset = index
        for i in pages.indices {
            if offset < pages[i].count {
                return (i, offset)
            }
            offset -= pages[i].count
        }
        preconditionFailure("Child index out of bounds")
    }

    package mutating func insert(_ id: UInt64, at index: Int) {
        precondition(index >= 0 && index <= count)
        if let right = appendOrSplit(id, at: index) {
            pages = [self, right]
            ids = []
            count += right.count
        }
    }

    private mutating func appendOrSplit(_ id: UInt64, at index: Int) -> Self? {
        if pages.isEmpty {
            ids.insert(id, at: index)
        } else {
            let (page, offset) = locate(index)
            if let right = pages[page].appendOrSplit(id, at: offset) {
                pages.insert(right, at: page + 1)
            }
        }
        count += 1
        guard Swift.max(ids.count, pages.count) > Self.capacity else { return nil }
        var right: Self = []
        let middle = Self.capacity / 2
        if pages.isEmpty {
            right.ids = Array(ids[middle...])
            ids.removeSubrange(middle...)
            right.count = right.ids.count
        } else {
            right.pages = Array(pages[middle...])
            pages.removeSubrange(middle...)
            right.count = right.pages.reduce(0) { $0 + $1.count }
        }
        count -= right.count
        return right
    }

    /// A child appears only once. Find its path without mutating siblings,
    /// then detach just that path. Bulk removal uses the predicate below.
    mutating func remove(_ id: UInt64) {
        guard let index = position(of: id) else { return }
        remove(at: index)
        while pages.count == 1 { self = pages[0] }
    }

    private func position(of id: UInt64) -> Int? {
        if pages.isEmpty { return ids.firstIndex(of: id) }
        var base = 0
        for page in pages {
            if let index = page.position(of: id) { return base + index }
            base += page.count
        }
        return nil
    }

    private mutating func remove(at index: Int) {
        if pages.isEmpty {
            ids.remove(at: index)
        } else {
            let (page, offset) = locate(index)
            pages[page].remove(at: offset)
            if pages[page].isEmpty { pages.remove(at: page) }
        }
        count -= 1
    }

    /// Inspect pages by value. Taking an inout subscript for each
    /// candidate would detach every page even when it had no match.
    mutating func removeAll(where matches: (UInt64) -> Bool) {
        prune(matches)
        while pages.count == 1 { self = pages[0] }
    }

    private mutating func prune(_ matches: (UInt64) -> Bool) {
        if pages.isEmpty {
            guard ids.contains(where: matches) else { return }
            ids.removeAll(where: matches)
            count = ids.count
            return
        }
        for i in pages.indices.reversed() {
            var page = pages[i]
            let before = page.count
            page.prune(matches)
            guard page.count != before else { continue }
            count -= before - page.count
            if page.isEmpty { pages.remove(at: i) } else { pages[i] = page }
        }
    }
}
