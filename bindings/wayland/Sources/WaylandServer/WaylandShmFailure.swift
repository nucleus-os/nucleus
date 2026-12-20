import WaylandProtocolTypes

/// Capture the originating resource before leaving request dispatch. A
/// worker completion must never look up an object by its wire number alone.
@MainActor
enum ShmRequestOrigin {
    case createPool(WaylandObjectIdentity)
    case resize(WaylandObjectIdentity)
    case createBuffer(WaylandObjectIdentity)

    func fail(_ connection: WaylandServerConnection, _ failure: ShmFailure) {
        // The client broke no rule of the pool; there is no room for its copy.
        guard failure != .exhausted else { return connection.fail(.capacity) }
        let target: WaylandObjectIdentity
        let code: UInt32
        switch self {
        case .createPool(let shm):
            target = shm
            code = (failure == .geometry ? WlShmError.invalidStride : .invalidFd).rawValue
        case .resize(let pool):
            target = pool
            // Earlier peers expect the historical invalid_fd for shrink.
            code =
                pool.version >= 3
                ? WlShmPoolError.invalidStride.rawValue : WlShmError.invalidFd.rawValue
        case .createBuffer(let pool):
            target = pool
            // Before v3 the pool used the wl_shm enum on the pool resource.
            if pool.version >= 3 {
                code = (failure == .format ? WlShmPoolError.invalidFormat : .invalidStride).rawValue
            } else {
                code = (failure == .format ? WlShmError.invalidFormat : .invalidStride).rawValue
            }
        }
        guard target.client == connection.client, connection.end == nil else { return }
        guard target.isLive else {
            connection.fail(.protocolError)
            return
        }
        let message =
            switch failure {
            case .format: "Unsupported SHM format"
            case .geometry: "Invalid SHM extent or layout"
            case .backing, .interruptedTransfer, .exhausted: "SHM storage unavailable"
            }
        connection.fail(.protocolError, object: target.id, code: code, message: message)
    }
}
