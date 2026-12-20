internal import DmaBufLayout
// Client-buffer KMS import for direct scanout.
//
// A committed client dmabuf is imported for the renderer as a Vulkan texture; the
// core dups the client fds for that import, so the originals stay owned by the
// client's DmabufBuffer. To scan the same buffer out on the primary plane it must
// also become a KMS framebuffer, which is a *separate* import: dup the client fds
// again at commit time (they are only borrowed later), and lazily turn them into a
// GEM handle (`drmPrimeFDToHandle`) + a `DrmFramebuffer` on first scanout need.
//
// LIFETIME: the dup'd fds are held for the buffer's life. `drmPrimeFDToHandle`
// returns the same GEM handle for the same buffer, so the device's handle table
// counts references and closes a handle with its last `GemHandle`. The
// framebuffer retains the handles it references, and the table retains the DRM
// device. A `ClientScanoutBuffer` is replaced when the surface commits a new
// buffer and dropped at surface teardown; a pending flip retains its buffer
// until KMS reports that the replacement latched.

#if canImport(Glibc)
import Drm
import Glibc
#endif
import CompositorDrmC
internal import NucleusSynchronization
internal import Renderer
internal import RendererVulkan
import Tracy

/// Applies to imported storage only. The compositor allocates its own
/// primary buffers with GBM scanout usage. NVIDIA's DRM PRIME import and
/// framebuffer creation accept memory without proving physical contiguity.
/// Even the GEM object type does not distinguish safe allocations.
enum ClientScanoutPolicy: Equatable {
    case supported
    case unverifiedStorage

    init(driver: String?) {
        guard let driver, !driver.isEmpty, driver != "nvidia-drm" else {
            self = .unverifiedStorage
            return
        }
        self = .supported
    }
}

/// Storage eligibility and color conversion have separate qualification
/// requirements. Keep discovering the pipeline even when declining it so
/// every commit can explicitly bypass stale color state.
struct DisplayDriverPolicy {
    let storage: ClientScanoutPolicy
    let allowsPlaneConversion: Bool

    init(driver: String?) {
        storage = ClientScanoutPolicy(driver: driver)
        // A visible green cast accompanied NVIDIA plane conversion on an
        // sRGB profile. Require independent panel evidence before reuse.
        allowsPlaneConversion = driver?.isEmpty == false && driver != "nvidia-drm"
    }

    init(display: DrmDeviceLifetime) {
        guard let version = unsafe drmGetVersion(display.fileDescriptor) else {
            self.init(driver: nil)
            return
        }
        defer { unsafe drmFreeVersion(version) }
        // libdrm owns the terminated driver name until drmFreeVersion.
        guard let name = unsafe version.pointee.name else {
            self.init(driver: nil)
            return
        }
        unsafe self.init(driver: String(validatingCString: name))
    }
}

/// Per-device GEM-handle refcount. `drmPrimeFDToHandle` returns the SAME handle for
/// the same underlying dmabuf on one device fd, and handles are not refcounted across
/// imports — so two `ClientScanoutBuffer`s importing the same buffer (a shared
/// `wl_buffer`, or a re-import before the first retires) share one handle, and a naive
/// per-buffer `drmCloseBufferHandle` would close it out from under the other (and the
/// recycled handle number could then alias a different buffer). The table closes a
/// handle when its last `GemHandle` is released.
///
/// The renderer imports and the display lets go, each on any thread. The lock
/// covers each ioctl with its count: an import that returned a handle has
/// counted it before another thread can find the count at zero and close it.
final class GemHandleTable: Sendable {
    let device: DrmDeviceLifetime
    private let references = Lock<[UInt32: Int]>([:])

    init(device: DrmDeviceLifetime) { self.device = device }

    /// Import a dmabuf fd to a (possibly shared) GEM handle, or nil on failure.
    func importHandle(fd: Int32) -> GemHandle? {
        let imported: UInt32? = references.withLock { references in
            var handle: UInt32 = 0
            guard unsafe drmPrimeFDToHandle(device.fileDescriptor, fd, &handle) == 0,
                handle != 0
            else { return nil }
            references[handle, default: 0] += 1
            return handle
        }
        return imported.map { GemHandle(table: self, value: $0) }
    }

    /// Drop one reference to `handle`, closing it only at zero.
    fileprivate func release(_ handle: UInt32) {
        references.withLock { references in
            guard let count = references[handle] else { return }
            if count <= 1 {
                references.removeValue(forKey: handle)
                _ = drmCloseBufferHandle(device.fileDescriptor, handle)
            } else {
                references[handle] = count - 1
            }
        }
    }
}

/// One reference to a GEM handle in a device's table.
final class GemHandle: Sendable {
    private let table: GemHandleTable
    let value: UInt32

    fileprivate init(table: GemHandleTable, value: UInt32) {
        self.table = table
        self.value = value
    }

    deinit { table.release(value) }
}

/// A client's buffer as a display may scan it out. The renderer makes it when
/// it imports the buffer, and each display that shows it keeps it.
final class ClientScanoutBuffer: Sendable {
    private let gemTable: GemHandleTable
    let width: UInt32
    let height: UInt32
    let format: UInt32
    let modifier: UInt64

    /// The unique dup'd source fds, closed with this.
    private let dupedFds: [Int32]
    /// Per-plane layout referencing the dup'd fds: (fd, offset, stride).
    private let planes: [(fd: Int32, offset: UInt32, stride: UInt32)]
    /// KMS borrows the descriptor during each ioctl. A failed promotion
    /// or another output must be able to wait on the very same acquire.
    let acquireFence: SyncFile?

    /// The one import into the display device, attempted when a display first
    /// needs it. A buffer that fails is not retried every frame.
    private enum Import {
        case untried
        case tried(DrmFramebuffer?)
    }
    private let imported = Lock(Import.untried)

    let attachment: ClientAttachment

    private init(
        gemTable: GemHandleTable,
        width: UInt32, height: UInt32, format: UInt32, modifier: UInt64,
        dupedFds: [Int32], planes: [(fd: Int32, offset: UInt32, stride: UInt32)],
        attachment: ClientAttachment, acquireFence: SyncFile?
    ) {
        self.gemTable = gemTable
        self.width = width
        self.height = height
        self.format = format
        self.modifier = modifier
        self.dupedFds = dupedFds
        self.planes = planes
        self.attachment = attachment
        self.acquireFence = acquireFence
    }

    /// Dup the client's dmabuf fds and retain the layout for a later KMS import.
    /// `fd` is the descriptor's primary fd; a plane's own `fd` (>= 0) overrides it, and
    /// planes sharing a source fd share a single dup. Returns nil (closing any dup made)
    /// if a `dup` fails or there are no planes.
    static func retain(
        gemTable: GemHandleTable, fd: Int32, width: UInt32,
        height: UInt32,
        format: UInt32, modifier: UInt64, planes sourcePlanes: [DmaBufPlane],
        attachment: ClientAttachment, acquireFence: SyncFile? = nil
    ) -> ClientScanoutBuffer? {
        guard !sourcePlanes.isEmpty else { return nil }
        var dupBySource: [Int32: Int32] = [:]
        var duped: [Int32] = []
        var layout: [(fd: Int32, offset: UInt32, stride: UInt32)] = []
        for plane in sourcePlanes {
            let source = plane.fd >= 0 ? plane.fd : fd
            let dupFd: Int32
            if let existing = dupBySource[source] {
                dupFd = existing
            } else {
                let d = dup(source)
                guard d >= 0 else {
                    for fd in duped { close(fd) }
                    return nil
                }
                dupBySource[source] = d
                duped.append(d)
                dupFd = d
            }
            layout.append(
                (
                    fd: dupFd,
                    offset: UInt32(truncatingIfNeeded: plane.offset),
                    stride: UInt32(truncatingIfNeeded: plane.rowPitch)
                ))
        }
        return ClientScanoutBuffer(
            gemTable: gemTable,
            width: width, height: height, format: format, modifier: modifier,
            dupedFds: duped, planes: layout, attachment: attachment,
            acquireFence: acquireFence)
    }

    /// The KMS framebuffer id for this client buffer, importing it once on first call
    /// (`drmPrimeFDToHandle` per unique fd → `DrmFramebuffer`). Returns 0 if the import
    /// failed. The fb is retained as long as this.
    func framebufferId() -> UInt32 {
        imported.withLock { imported in
            switch imported {
            case .tried(let framebuffer): return framebuffer?.id ?? 0
            case .untried:
                let framebuffer = makeFramebuffer()
                imported = .tried(framebuffer)
                return framebuffer?.id ?? 0
            }
        }
    }

    private func makeFramebuffer() -> DrmFramebuffer? {
        let zone = Trace.beginZone("display.client_framebuffer")
        defer { zone.end() }
        var handleBySource: [Int32: GemHandle] = [:]
        var handles: [GemHandle] = []
        for plane in planes {
            if let existing = handleBySource[plane.fd] {
                handles.append(existing)
                continue
            }
            guard let handle = gemTable.importHandle(fd: plane.fd) else { return nil }
            handleBySource[plane.fd] = handle
            handles.append(handle)
        }
        // Client buffers carry an explicit modifier; creation rejects implicit ones.
        return DrmFramebuffer(
            device: gemTable.device, handleOwner: handles, width: width,
            height: height, pixelFormat: format, handles: handles.map(\.value),
            pitches: planes.map(\.stride), offsets: planes.map(\.offset),
            modifiers: planes.map { _ in modifier })
    }

    /// The framebuffer holds the buffer by its handles, not by these.
    deinit { for fd in dupedFds { close(fd) } }
}
