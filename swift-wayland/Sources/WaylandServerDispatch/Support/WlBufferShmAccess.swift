package import WaylandProtocolTypes
package import WaylandServer

extension WaylandDisplay {
    package convenience init?() {
        let shm = WlShmServer.global(implementation: SharedMemory()) { _, handle in
            handle.sendFormat(format: .argb8888)
            handle.sendFormat(format: .xrgb8888)
        }
        self.init(
            display: WlDisplayServer.self, registry: WlRegistryServer.self,
            fixes: WlFixesServer.self, sharedMemory: shm)
    }
}

@MainActor private final class SharedMemory: WlShmRequests {
    func createPool(
        _ request: WaylandRequest<WlShmServer>, id: WlNewId<WlShmPoolServer>,
        fd: consuming WaylandOwnedFileDescriptor, size: Int32
    ) {
        guard let pool = ShmPool.create(request: request, fd: fd, size: size) else { return }
        id.create { _ in pool }
    }
}

extension ShmPool: WlShmPoolRequests {
    package func resize(_ request: WaylandRequest<WlShmPoolServer>, size: Int32) {
        resize(request: request, size: size)
    }
    package func createBuffer(
        _ request: WaylandRequest<WlShmPoolServer>, id: WlNewId<WlBufferServer>,
        offset: Int32, width: Int32, height: Int32, stride: Int32, format: WlShmFormat
    ) {
        guard
            let owner = buffer(
                request: request, format: format.rawValue,
                offset: offset, width: width, height: height, stride: stride)
        else { return }
        id.create { _ in owner }
    }
}

extension WaylandResourceReference where Interface == WlBufferServer {
    package var shmMetadata: WaylandShmMetadata? {
        retainedSemanticOwner(as: WaylandShmBuffer.self)?.metadata
    }
}
