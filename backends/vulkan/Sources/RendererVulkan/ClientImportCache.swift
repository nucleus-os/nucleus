/// What a device owner made of one client allocation and can keep between
/// its buffer's attachments: a Vulkan import or a KMS framebuffer.
package protocol ClientImport: AnyObject {
    /// The protocol owner's object for the buffer, nil once it is gone.
    var buffer: AnyObject? { get }
    /// The client the device charges for the import.
    var client: UInt64 { get }
}

/// The imports a device owner keeps for live buffers, each until its buffer
/// is destroyed, so the buffer's next attachment imports nothing.
///
/// A client's own pool decides how many buffers it reuses. The limits bound
/// a client that makes buffers without end, and all clients together. A
/// client over its limit loses its own least recently used import, and the
/// device over its limit loses the least recently used of any client's.
/// Neither limit counts bytes: the protocol owner holds each live buffer's
/// planes whether or not the device keeps an import of them.
package struct ClientImportCache<Import: ClientImport> {
    let clientLimit: Int
    let deviceLimit: Int
    /// Least recently used first.
    package private(set) var imports: [Import] = []

    /// A native window's pool reuses three buffers, so sixteen covers a
    /// client's five windows; sixty-four covers a desktop of such clients.
    package init(clientLimit: Int = 16, deviceLimit: Int = 64) {
        precondition(clientLimit > 0 && deviceLimit >= clientLimit)
        self.clientLimit = clientLimit
        self.deviceLimit = deviceLimit
    }

    /// Take the import kept for `buffer`, if any.
    package mutating func take(_ buffer: AnyObject) -> Import? {
        guard let index = imports.firstIndex(where: { $0.buffer === buffer }) else { return nil }
        return imports.remove(at: index)
    }

    /// Keep `kept` for its buffer's next attachment, and return how many
    /// imports the limits evicted for it. An import whose buffer is gone is
    /// not kept, nor a second one of a buffer two uses imported at once.
    package mutating func keep(_ kept: Import) -> Int {
        guard let buffer = kept.buffer, !imports.contains(where: { $0.buffer === buffer })
        else { return 0 }
        imports.append(kept)
        var evicted = 0
        while imports.count(where: { $0.client == kept.client }) > clientLimit,
            let oldest = imports.firstIndex(where: { $0.client == kept.client })
        {
            imports.remove(at: oldest)
            evicted += 1
        }
        while imports.count > deviceLimit {
            imports.removeFirst()
            evicted += 1
        }
        return evicted
    }

    /// Drop the import kept for `buffer`, which its client destroyed.
    package mutating func release(_ buffer: AnyObject) {
        imports.removeAll { $0.buffer === buffer }
    }

    /// Drop the imports whose buffers are gone.
    package mutating func dropReleased() {
        imports.removeAll { $0.buffer == nil }
    }

    package mutating func removeAll() { imports.removeAll() }
}
