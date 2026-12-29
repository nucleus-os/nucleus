internal import DmaBufLayout
// Client-buffer KMS import for direct scanout.
//
// A committed client dmabuf is imported for the renderer as a Vulkan texture; the
// core dups the client fds for that import, so the originals stay owned by the
// client's DmabufBuffer. To scan the same buffer out on the primary plane it must
// also become a KMS framebuffer, which is a *separate* import: dup the client fds
// when the buffer first attaches (they are only borrowed later), and lazily turn
// them into a GEM handle (`drmPrimeFDToHandle`) + a `DrmFramebuffer` on first
// scanout need.
//
// LIFETIME: a `ClientFramebuffer` holds the dup'd fds and the framebuffer for
// the buffer's life, which the scanout renderer bounds per client.
// `drmPrimeFDToHandle` returns the same GEM handle for the same buffer, so the
// device's handle table counts references and closes a handle with its last
// `GemHandle`. The framebuffer retains the handles it references, and the
// table retains the DRM device. A `ClientScanoutBuffer`, one attachment of the
// buffer, is replaced when the surface commits a new buffer and dropped at
// surface teardown; a pending flip retains its attachment until KMS reports
// that the replacement latched.

#if canImport(Glibc)
import Drm
import Glibc
#endif
import CompositorDrmC
internal import NucleusSynchronization
internal import Renderer
internal import RendererVulkan
import Tracy

/// Whether a display device's driver can be trusted with memory a client
/// allocated. The compositor allocates its own primary buffers with GBM
/// scanout usage.
enum ClientScanoutPolicy: Sendable {
    /// The driver refuses a framebuffer its display cannot read.
    case supported
    /// The driver takes any memory, so each buffer is asked about first.
    case checked(NvidiaDisplayMemory)
    /// Nothing tells which buffers the display can read.
    case unverifiedStorage

    /// The policy for `driver`; `displayMemory` opens NVIDIA's check.
    init(driver: String?, displayMemory: () -> NvidiaDisplayMemory?) {
        switch driver {
        case nil, "": self = .unverifiedStorage
        case "nvidia-drm": self = displayMemory().map(Self.checked) ?? .unverifiedStorage
        default: self = .supported
        }
    }

    /// Whether any client's buffer can reach the display.
    var takesClientBuffers: Bool {
        if case .unverifiedStorage = self { return false }
        return true
    }

    /// Whether the display can read the memory behind each of `descriptors`,
    /// imported through `table`.
    func reads(_ descriptors: some Sequence<Int32>, through table: GemHandleTable) -> Bool {
        switch self {
        case .supported: true
        case .unverifiedStorage: false
        case .checked(let memory):
            descriptors.allSatisfy { descriptor in
                guard let handle = try? table.importHandle(fd: descriptor) else { return false }
                return withExtendedLifetime(handle) { memory.isReadable(handle.value) }
            }
        }
    }
}

/// Storage eligibility and color conversion have separate qualification
/// requirements. Keep discovering the pipeline even when declining it so
/// every commit can explicitly bypass stale color state.
struct DisplayDriverPolicy {
    let storage: ClientScanoutPolicy
    private let isIdentified: Bool
    private let isNvidia: Bool

    init(driver: String?, displayMemory: () -> NvidiaDisplayMemory? = { nil }) {
        storage = ClientScanoutPolicy(driver: driver, displayMemory: displayMemory)
        isIdentified = driver?.isEmpty == false
        isNvidia = driver == "nvidia-drm"
    }

    /// Whether `planes` convert colors on this driver. NVIDIA's do with the
    /// CRTC's output curve, whose link checksums match the final pass. A
    /// visible green cast accompanied conversion on its planes alone.
    func converts(on planes: DrmPlaneColorPipelines) -> Bool {
        isIdentified && (!isNvidia || planes.hasOutputCurve)
    }

    /// How a plane with `properties` that converts through `pipelines` decodes
    /// YCbCr on this driver; nil where it does not.
    func decoding(
        _ properties: DrmDecodingProperties?, through pipelines: DrmPlaneColorPipelines?
    ) -> DrmPlaneDecoding? {
        guard isIdentified else { return nil }
        if isNvidia { return pipelines?.startsWithMatrix == true ? .pipeline : nil }
        return properties.map(DrmPlaneDecoding.properties)
    }

    /// This driver completes a commit as soon as it took it, and dates the
    /// completion with the refresh before the one that shows it. A separate
    /// observation of the image tells when a frame showed.
    var usesImageTiming: Bool { isNvidia }

    /// The first two timed drivers expose identical CRTC properties. Only
    /// the second permits independent motion. Check the loaded pair once
    /// per binding, never the package on disk or a render node number.
    func supportsTimedMotion(fd: Int32, mode: DrmModeInfo) -> Bool {
        guard isNvidia, mode.isProgressive, mode.vscan <= 1,
            mode.hdisplay == 3840, mode.vdisplay == 2160, mode.clock == 1_188_000,
            mode.htotal == 4400, mode.vtotal == 2250
        else { return false }
        var found: drmDevicePtr?
        guard unsafe drmGetDevice2(fd, 0, &found) == 0, let node = unsafe found else {
            return false
        }
        defer { unsafe drmFreeDevice(&found) }
        guard unsafe node.pointee.bustype == DRM_BUS_PCI,
            let pci = unsafe node.pointee.deviceinfo.pci,
            unsafe pci.pointee.vendor_id == 0x10de, unsafe pci.pointee.device_id == 0x2684
        else { return false }
        return Self.buildID("nvidia_drm") == "25f9db7988aff390b02fb3c9ec373b2980e6db8f"
            && Self.buildID("nvidia_modeset") == "8cac54feaad7155c548a55eb3092083cb15ca4b5"
    }

    private static func buildID(_ module: String) -> String? {
        let path = "/sys/module/\(module)/notes/.note.gnu.build-id"
        let fd = path.withCString { unsafe open($0, O_RDONLY | O_CLOEXEC) }
        guard fd >= 0 else { return nil }
        defer { _ = close(fd) }
        // One little-endian GNU ELF note with a 20-byte descriptor.
        var note = [UInt8](repeating: 0, count: 37)
        guard unsafe read(fd, &note, 37) == 36,
            note.prefix(16).elementsEqual([4, 0, 0, 0, 20, 0, 0, 0, 3, 0, 0, 0, 71, 78, 85, 0])
        else { return nil }
        return note[16..<36].map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    static func admit(
        driver: String?, path: String, monotonic: Bool, crtcs: () -> [[DrmPropertyEntry]]
    ) throws(DisplayBringUpFailure) -> String {
        guard let driver, !driver.isEmpty else { throw .unidentifiedDriver(device: path) }
        if driver == "nouveau" { throw .missingNvidiaClock(device: path) }
        guard driver == "nvidia-drm" else { return driver }
        let properties = crtcs()
        guard monotonic, !properties.isEmpty,
            properties.allSatisfy({ entries in
                func revision(_ name: String) -> Bool {
                    entries.contains { $0.name == name && $0.immutable && $0.value == 1 }
                }
                func transient(_ name: String, maximum: UInt64) -> Bool {
                    entries.contains {
                        $0.name == name && !$0.immutable && $0.id != 0 && $0.value == 0
                            && $0.range == 0...maximum
                    }
                }
                return revision("NV_NUCLEUS_VBLANK_CLOCK") && revision("NV_NUCLEUS_IMAGE_ABI")
                    && transient("NV_NUCLEUS_OBSERVE", maximum: 1)
                    && transient("NV_NUCLEUS_EARLIEST_PTIMER", maximum: .max)
            })
        else { throw .missingNvidiaClock(device: path) }
        return driver
    }

    /// Check the opened scanout node. A render node or an installed package
    /// says nothing about the device that owns this connector.
    static func admit(fd: Int32, path: String, caps: DrmCaps) throws(DisplayBringUpFailure)
        -> String
    {
        guard let version = unsafe drmGetVersion(fd) else {
            throw .unidentifiedDriver(device: path)
        }
        defer { unsafe drmFreeVersion(version) }
        // libdrm owns the terminated driver name until drmFreeVersion.
        guard let name = unsafe version.pointee.name else {
            throw .unidentifiedDriver(device: path)
        }
        let driver = unsafe String(validatingCString: name)
        return try admit(driver: driver, path: path, monotonic: caps.timestampMonotonic) {
            guard let resources = DrmResources(fd: fd) else { return [] }
            return resources.crtcIds.map {
                DrmProperties.enumerate(fd: fd, objectId: $0, kind: .crtc)
            }
        }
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

    /// Import a dmabuf fd to a (possibly shared) GEM handle.
    func importHandle(fd: Int32) throws(DrmRefusal) -> GemHandle {
        let imported: Result<UInt32, DrmRefusal> = references.withLock { references in
            var handle: UInt32 = 0
            guard unsafe drmPrimeFDToHandle(device.fileDescriptor, fd, &handle) == 0,
                handle != 0
            else { return .failure(DrmRefusal(code: errno == 0 ? EINVAL : errno)) }
            references[handle, default: 0] += 1
            return .success(handle)
        }
        return GemHandle(table: self, value: try imported.get())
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

/// One client buffer as the display device can scan it out, shared by every
/// attachment of the buffer. The scanout renderer keeps it while the buffer
/// lives, so the buffer becomes a framebuffer once.
final class ClientFramebuffer: Sendable {
    private let gemTable: GemHandleTable
    let width: UInt32
    let height: UInt32
    let format: UInt32
    let modifier: UInt64

    /// The unique dup'd source fds, closed with this.
    private let dupedFds: [Int32]
    /// Per-plane layout referencing the dup'd fds: (fd, offset, stride).
    private let planes: [(fd: Int32, offset: UInt32, stride: UInt32)]

    /// The one import into the display device, attempted when a display first
    /// needs it. A refusal the buffer itself causes is final; a device short
    /// of room is asked again at the next need.
    private enum Import {
        case untried
        case made(DrmFramebuffer)
        case incompatible
    }
    private struct State {
        var imported = Import.untried
        /// Each time the display device was asked for the framebuffer.
        var attempts = 0
    }
    private let state = Lock(State())

    private init(
        gemTable: GemHandleTable,
        width: UInt32, height: UInt32, format: UInt32, modifier: UInt64,
        dupedFds: [Int32], planes: [(fd: Int32, offset: UInt32, stride: UInt32)]
    ) {
        self.gemTable = gemTable
        self.width = width
        self.height = height
        self.format = format
        self.modifier = modifier
        self.dupedFds = dupedFds
        self.planes = planes
    }

    /// Dup the client's dmabuf fds and retain the layout for a later KMS import.
    /// `fd` is the descriptor's primary fd; a plane's own `fd` (>= 0) overrides it, and
    /// planes sharing a source fd share a single dup. Returns nil (closing any dup made)
    /// if a `dup` fails or there are no planes.
    static func retain(
        gemTable: GemHandleTable, fd: Int32, width: UInt32,
        height: UInt32,
        format: UInt32, modifier: UInt64, planes sourcePlanes: [DmaBufPlane]
    ) -> ClientFramebuffer? {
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
        return ClientFramebuffer(
            gemTable: gemTable,
            width: width, height: height, format: format, modifier: modifier,
            dupedFds: duped, planes: layout)
    }

    /// The KMS framebuffer id for this client buffer, made on the first call
    /// (`drmPrimeFDToHandle` per unique fd → `DrmFramebuffer`); 0 while the
    /// device refuses it. The framebuffer lives as long as this.
    func framebufferId() -> UInt32 {
        state.withLock { state in
            switch state.imported {
            case .made(let framebuffer): return framebuffer.id
            case .incompatible: return 0
            case .untried:
                state.attempts += 1
                do throws(DrmRefusal) {
                    let framebuffer = try makeFramebuffer()
                    state.imported = .made(framebuffer)
                    return framebuffer.id
                } catch {
                    if error.isIncompatible { state.imported = .incompatible }
                    return 0
                }
            }
        }
    }

    /// Whether the display behind `policy` can read the buffer's memory.
    func isReadable(under policy: ClientScanoutPolicy) -> Bool {
        policy.reads(dupedFds, through: gemTable)
    }

    /// How many times a display asked the device for the framebuffer.
    var framebufferAttempts: Int { state.withLock(\.attempts) }

    private func makeFramebuffer() throws(DrmRefusal) -> DrmFramebuffer {
        let zone = Trace.beginZone("display.client_framebuffer")
        defer { zone.end() }
        var handleBySource: [Int32: GemHandle] = [:]
        var handles: [GemHandle] = []
        for plane in planes {
            if let existing = handleBySource[plane.fd] {
                handles.append(existing)
                continue
            }
            let handle = try gemTable.importHandle(fd: plane.fd)
            handleBySource[plane.fd] = handle
            handles.append(handle)
        }
        // Client buffers carry an explicit modifier; creation rejects implicit ones.
        return try DrmFramebuffer(
            device: gemTable.device, handleOwner: handles, width: width,
            height: height, pixelFormat: format, handles: handles.map(\.value),
            pitches: planes.map(\.stride), offsets: planes.map(\.offset),
            modifiers: planes.map { _ in modifier })
    }

    /// The framebuffer holds the buffer by its handles, not by these.
    deinit { for fd in dupedFds { close(fd) } }
}

/// One attachment of a client buffer as a display may scan it out. The
/// renderer makes it when it imports the attachment, and each display that
/// shows it keeps it.
final class ClientScanoutBuffer: Sendable {
    let framebuffer: ClientFramebuffer
    /// KMS borrows the descriptor during each ioctl. A failed promotion
    /// or another output must be able to wait on the very same acquire.
    let acquireFence: SyncFile?
    let attachment: ClientAttachment

    init(
        _ framebuffer: ClientFramebuffer, attachment: ClientAttachment,
        acquireFence: SyncFile? = nil
    ) {
        self.framebuffer = framebuffer
        self.attachment = attachment
        self.acquireFence = acquireFence
    }

    var width: UInt32 { framebuffer.width }
    var height: UInt32 { framebuffer.height }
    var format: UInt32 { framebuffer.format }
    var modifier: UInt64 { framebuffer.modifier }
    func framebufferId() -> UInt32 { framebuffer.framebufferId() }
}
