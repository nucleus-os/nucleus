import Glibc

/// Render-server-owned DRM primary-node session: the display devices the
/// session opened through its seat. The render-server runtime injects its
/// libseat device operations and owns this object until reactor shutdown has
/// completed.
@MainActor
@safe package final class DrmSession {
    private var openDevice: ((UnsafePointer<CChar>?) -> Int32)?
    private var closeDevice: ((Int32) -> Void)?

    /// The primary nodes it opened and has not closed.
    package private(set) var fds: Set<Int32> = []

    package init() {}

    package func installDeviceSeat(
        open: @escaping (UnsafePointer<CChar>?) -> Int32,
        close: @escaping (Int32) -> Void
    ) {
        unsafe openDevice = open
        closeDevice = close
    }

    /// Open the primary node at `path` through the seat; -1 when it cannot.
    package func open(path: UnsafePointer<CChar>?) -> Int32 {
        guard let path = unsafe path else { return -1 }
        guard let openDevice = unsafe openDevice else { return -1 }
        let opened = unsafe openDevice(path)
        guard opened >= 0 else { return -1 }
        fds.insert(opened)
        return opened
    }

    /// Close `fd` through the seat, once, if it opened it.
    package func close(_ fd: Int32) {
        guard fds.remove(fd) != nil else { return }
        closeDevice?(fd)
    }
}
