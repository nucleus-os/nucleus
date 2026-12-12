struct PendingShmUpload {
    let image: ClientShmImage
    let generation: UInt64
}

/// Last-writer-wins queue keyed by stable client texture id. At most one owned
/// snapshot waits per surface while the renderer is busy.
@MainActor
struct PendingShmUploadQueue {
    private var entries: [UInt64: PendingShmUpload] = [:]
    private(set) var byteCount: UInt64 = 0
    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }

    mutating func enqueue(_ upload: PendingShmUpload, for id: UInt64) -> Bool {
        let replaced = entries[id] != nil
        if let old = entries[id] {
            byteCount &-= UInt64(old.image.byteCount)
        }
        entries[id] = upload
        byteCount &+= UInt64(upload.image.byteCount)
        return replaced
    }

    mutating func drain() -> [UInt64: PendingShmUpload] {
        let result = entries
        entries.removeAll(keepingCapacity: true)
        byteCount = 0
        return result
    }

    mutating func remove(_ id: UInt64) -> PendingShmUpload? {
        guard let removed = entries.removeValue(forKey: id) else { return nil }
        byteCount &-= UInt64(removed.image.byteCount)
        return removed
    }

    mutating func removeAll() {
        entries.removeAll()
        byteCount = 0
    }
}
