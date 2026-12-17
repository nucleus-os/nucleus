// zwp_linux_dmabuf_v1 on the router. Lets a client wrap a set of dmabuf planes
// (one fd per plane, shared from the GPU) into a wl_buffer the compositor can
// scan out or sample directly. The router owns the params accumulation, the
// structural validation + protocol errors, the created/failed handshake, and the
// v4+ feedback (format table + tranches); the render side (delegate) supplies the
// importable format/modifier set, the main device, and the actual import.
//
// Advanced to the protocol's v5. The
// delivered plane fds are owned by the server: held by the buffer once imported,
// closed by the params/buffer owner otherwise.

import Glibc
import Tracy
import CompositorServer
import LinuxPrimitives
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

/// One advertised format + DRM modifier the compositor can import.
struct DmabufFormat: Hashable {
    var format: UInt32
    var modifier: UInt64
}

/// One dmabuf plane plus its shared, single-close fd owner.
struct DmabufPlane {
    let fdOwner: LinuxSharedFileDescriptor
    var offset: UInt32
    var stride: UInt32

    init(consumingFd fd: Int32, offset: UInt32, stride: UInt32) {
        fdOwner = LinuxSharedFileDescriptor(adopting: fd)
        self.offset = offset
        self.stride = stride
    }

    /// The size of the buffer behind the plane's descriptor, or nil when the
    /// descriptor cannot report one.
    borrowing func bufferSize() -> UInt64? {
        fdOwner.withBorrowedDescriptor { descriptor in
            let end = lseek(descriptor.rawValue, 0, SEEK_END)
            return end < 0 ? nil : UInt64(end)
        }
    }

    borrowing func withBorrowedDescriptor<Result: ~Copyable, Failure: Error>(
        _ body: (borrowing LinuxBorrowedFileDescriptor) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try fdOwner.withBorrowedDescriptor(body)
    }
}

/// A fully-specified dmabuf the render side is asked to import.
struct DmabufAttrs {
    let identity = RenderBufferIdentity()
    // Monotonic within the Wayland global. Never trace addresses or descriptors.
    var traceID: UInt64 = 0
    let width: Int32
    let height: Int32
    let format: UInt32
    let modifier: UInt64
    let planes: [DmabufPlane]
}

struct DmabufProbePlane: Sendable {
    let fd: Int32
    let offset: UInt32
    let stride: UInt32
}

struct DmabufProbeSnapshot: Sendable {
    let width: UInt32
    let height: UInt32
    let format: UInt32
    let modifier: UInt64
    let planes: [DmabufProbePlane]

    init?(_ attrs: DmabufAttrs) {
        guard attrs.width > 0, attrs.height > 0, !attrs.planes.isEmpty else {
            return nil
        }
        width = UInt32(attrs.width)
        height = UInt32(attrs.height)
        format = attrs.format
        modifier = attrs.modifier
        planes = attrs.planes.map { plane in
            plane.withBorrowedDescriptor {
                DmabufProbePlane(
                    fd: $0.rawValue,
                    offset: plane.offset,
                    stride: plane.stride)
            }
        }
    }
}

/// One output's scanout tranche: the layouts its primary plane scans out that
/// the renderer also samples, and the KMS device that scans them out.
struct DmabufScanoutTranche: Equatable {
    var device: UInt64
    var formats: [DmabufFormat]
}

/// The render seam. The router asks the delegate which formats/modifiers it can
/// import, the GPU main device, each output's scanout layouts, and to import a
/// fully-specified dmabuf.
@MainActor
protocol DmabufDelegate: AnyObject {
    func dmabufSupportedFormats() -> [DmabufFormat]
    func dmabufMainDevice() -> UInt64
    func dmabufScanoutTranche(outputID: UInt64) -> DmabufScanoutTranche?
    func dmabufImport(_ attrs: DmabufAttrs) -> Bool
}

@MainActor
@safe final class ZwpLinuxDmabuf {
    weak var delegate: (any DmabufDelegate)?

    /// The output each direct-scanout candidate surface is a candidate on,
    /// keyed by surface object id, as of the last refresh.
    private var scanoutCandidates: [UInt32: UInt64] = [:]
    /// Live surface feedback objects. Each resource owns its feedback; this
    /// list only finds them to resend.
    private var surfaceFeedbacks: [WeakDmabufFeedback] = []

    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            ZwpLinuxDmabufV1Server.global(
                implementation: self,
                advertisedVersion: 5,
                installed: { manager, handle in
                    if handle.version ?? 1 < 4 {
                        for format in manager.supportedFormats() {
                            if handle.supportsModifier {
                                handle.sendModifier(
                                    format: format.format,
                                    modifier_hi: UInt32(format.modifier >> 32),
                                    modifier_lo: UInt32(
                                        format.modifier & 0xffff_ffff))
                            } else {
                                handle.sendFormat(format: format.format)
                            }
                        }
                    }
                }))
    }

    func supportedFormats() -> [DmabufFormat] { delegate?.dmabufSupportedFormats() ?? [] }
    fileprivate func mainDevice() -> UInt64 { delegate?.dmabufMainDevice() ?? 0 }
    private var nextTraceID: UInt64 = 0

    fileprivate func importDmabuf(_ attrs: inout DmabufAttrs) -> Bool {
        nextTraceID &+= 1
        attrs.traceID = nextTraceID
        let zone = Trace.beginZone("desktop.buffer_probe")
        defer { zone.end() }
        if Trace.enabled { Trace.plot("frame.buffer", attrs.traceID) }
        let accepted = delegate?.dmabufImport(attrs) ?? false
        if Trace.enabled { Trace.plot("frame.imported", UInt64(accepted ? 1 : 0)) }
        return accepted
    }

    /// Record which surfaces are direct-scanout candidates, and on which
    /// output, then resend every surface feedback whose scanout tranche changed:
    /// its surface moved to another output, became or stopped being a
    /// candidate, or the output's planes changed.
    func refreshScanoutCandidates(_ candidates: [UInt32: UInt64]) {
        scanoutCandidates = candidates
        surfaceFeedbacks.removeAll { $0.feedback == nil }
        for entry in surfaceFeedbacks {
            guard let feedback = entry.feedback else { continue }
            let tranche = scanoutTranche(forSurface: feedback.surfaceObjectID)
            guard tranche != feedback.scanoutTranche else { continue }
            feedback.scanoutTranche = tranche
            sendFeedback(feedback.resource, scanout: tranche)
        }
    }

    /// The scanout tranche a surface's feedback carries: its candidate
    /// output's layouts, kept to those in the advertised table.
    private func scanoutTranche(forSurface surfaceObjectID: UInt32?) -> DmabufScanoutTranche? {
        guard let surfaceObjectID,
            let outputID = scanoutCandidates[surfaceObjectID],
            let tranche = delegate?.dmabufScanoutTranche(outputID: outputID)
        else { return nil }
        let advertised = Set(supportedFormats())
        let formats = tranche.formats.filter(advertised.contains)
        return formats.isEmpty
            ? nil : DmabufScanoutTranche(device: tranche.device, formats: formats)
    }

    /// Create a feedback object and emit one atomic update: a format table
    /// memfd, a main device, a scanout tranche when the surface is a
    /// direct-scanout candidate, and the render tranche covering all formats.
    /// Default feedback (`surfaceObjectID` nil) carries the render tranche only.
    fileprivate func makeFeedback(
        _ id: WlNewId<ZwpLinuxDmabufFeedbackV1Server>,
        surfaceObjectID: UInt32?
    ) {
        _ = id.create(
            owner: { handle in
                DmabufFeedback(resource: handle, surfaceObjectID: surfaceObjectID)
            },
            installed: { feedback in
                if surfaceObjectID != nil {
                    self.surfaceFeedbacks.append(WeakDmabufFeedback(feedback: feedback))
                }
                feedback.scanoutTranche = self.scanoutTranche(forSurface: surfaceObjectID)
                self.sendFeedback(feedback.resource, scanout: feedback.scanoutTranche)
            })
    }

    private func sendFeedback(
        _ resource:
            WaylandResourceHandle<ZwpLinuxDmabufFeedbackV1Server>,
        scanout: DmabufScanoutTranche?
    ) {
        let formats = supportedFormats()
        guard formats.count <= Int(UInt16.max) else {
            resource.postNoMemory()
            return
        }

        // format_table: packed { u32 format, u32 pad, u64 modifier } per entry.
        var table: [UInt8] = []
        for f in formats {
            appendLE32(&table, f.format)
            appendLE32(&table, 0)
            appendLE64(&table, f.modifier)
        }
        guard
            let tableFile = try? LinuxSealedFile(
                name: "nucleus-dmabuf-table",
                bytes: table)
        else {
            resource.postNoMemory()
            return
        }
        let tableSize = UInt32(tableFile.size)
        tableFile.withBorrowedDescriptor {
            _ = resource.sendFormatTable(
                fd: $0.rawValue,
                size: tableSize)
        }

        let mainDeviceBytes = Self.deviceBytes(mainDevice())
        resource.sendMainDevice(device: mainDeviceBytes)

        // The scanout tranche comes first: tranches are in preference order,
        // and a buffer the primary plane scans out skips composition.
        if let scanout {
            var indices: [UInt8] = []
            for format in scanout.formats {
                guard let index = formats.firstIndex(of: format) else { continue }
                appendLE16(&indices, UInt16(index))
            }
            resource.sendTrancheTargetDevice(device: Self.deviceBytes(scanout.device))
            resource.sendTrancheFormats(indices: indices)
            resource.sendTrancheFlags(flags: .scanout)
            resource.sendTrancheDone()
        }

        var indices: [UInt8] = []
        for i in 0..<formats.count { appendLE16(&indices, UInt16(i)) }
        resource.sendTrancheTargetDevice(device: mainDeviceBytes)
        resource.sendTrancheFormats(indices: indices)
        resource.sendTrancheFlags(flags: [])
        resource.sendTrancheDone()
        resource.sendDone()
    }

    private static func deviceBytes(_ device: UInt64) -> [UInt8] {
        var device = dev_t(device)
        return withUnsafeBytes(of: &device) { unsafe Array($0) }
    }
}

extension ZwpLinuxDmabuf: ZwpLinuxDmabufV1Requests {
    func createParams(
        _ request: WaylandRequest<ZwpLinuxDmabufV1Server>,
        params_id: WlNewId<ZwpLinuxBufferParamsV1Server>
    ) {
        _ = params_id.create { handle in
            ZwpLinuxBufferParams(resource: handle, manager: self)
        }
    }

    func getDefaultFeedback(
        _ request: WaylandRequest<ZwpLinuxDmabufV1Server>,
        id: WlNewId<ZwpLinuxDmabufFeedbackV1Server>
    ) {
        makeFeedback(id, surfaceObjectID: nil)
    }

    func getSurfaceFeedback(
        _ request: WaylandRequest<ZwpLinuxDmabufV1Server>,
        id: WlNewId<ZwpLinuxDmabufFeedbackV1Server>,
        surface: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        makeFeedback(id, surfaceObjectID: surface.owner(as: WlSurface.self)?.objectId)
    }
}

/// zwp_linux_buffer_params_v1 owner (Rule 9): accumulates planes, validates, and
/// produces a wl_buffer or a failure.
@MainActor
@safe final class ZwpLinuxBufferParams {
    private let resource: WaylandResourceHandle<ZwpLinuxBufferParamsV1Server>
    private weak var manager: ZwpLinuxDmabuf?
    private var planes: [Int: DmabufPlane] = [:]
    private var modifier: UInt64?
    private var used = false

    init(
        resource: WaylandResourceHandle<ZwpLinuxBufferParamsV1Server>,
        manager: ZwpLinuxDmabuf
    ) {
        self.resource = resource
        self.manager = manager
    }

    /// Validate the accumulated planes and assemble the attrs, or post the protocol
    /// error. Returns nil on error (the params is left used).
    private func assemble(
        width: Int32,
        height: Int32,
        format: UInt32,
        flags: UInt32
    ) -> DmabufAttrs? {
        guard !used else {
            resource.postError(.alreadyUsed, message: "params already used")
            return nil
        }
        used = true
        let modifier: UInt64
        do {
            let validated = try DmabufLayoutValidator.validate(
                width: width, height: height, format: format, flags: flags,
                indexedPlanes: planes.mapValues {
                    DmabufPlaneLayout(offset: $0.offset, stride: $0.stride)
                })
            for (index, plane) in validated.enumerated() {
                try DmabufLayoutValidator.validateExtent(
                    plane, bufferSize: planes[index]!.bufferSize())
            }
            modifier = try DmabufLayoutValidator.explicitModifier(self.modifier)
        } catch {
            let (protocolError, message) = Self.protocolError(for: error)
            resource.postError(protocolError, message: message)
            return nil
        }
        let ordered = (0..<planes.count).map { planes[$0]! }
        let supported =
            manager?.supportedFormats().contains(
                DmabufFormat(format: format, modifier: modifier)) ?? false
        guard supported else {
            resource.postError(
                .invalidFormat,
                message: "format/modifier not supported")
            return nil
        }
        return DmabufAttrs(
            width: width, height: height, format: format, modifier: modifier, planes: ordered)
    }

    private static func protocolError(
        for error: DmabufLayoutError
    ) -> (ZwpLinuxBufferParamsV1Error, String) {
        switch error {
        case .incompletePlanes: (.incomplete, "incomplete or gapped planes")
        case .unsupportedFormat: (.invalidFormat, "format is not a supported DMA-BUF format")
        case .invalidDimensions: (.invalidDimensions, "non-positive dimensions")
        case .unsupportedFlags: (.invalidFormat, "unsupported linux-dmabuf flags")
        case .invalidPlaneCount: (.invalidFormat, "format requires exactly one plane")
        case .zeroStride: (.outOfBounds, "zero plane stride")
        case .undersizedStride: (.outOfBounds, "plane stride is below the format's row size")
        case .layoutOverflow: (.outOfBounds, "plane layout overflows")
        case .planeOutOfBounds: (.outOfBounds, "plane extends past its buffer")
        case .mixedModifiers: (.invalidFormat, "all planes must use the same modifier")
        case .implicitModifier: (.invalidFormat, "buffers must name an explicit modifier")
        }
    }
}

extension ZwpLinuxBufferParams: ZwpLinuxBufferParamsV1Requests {
    // set_sampling_device(device) — since version 6. The compositor imports
    // every buffer on its one render device, which the protocol allows when
    // the client's target is not honored, so only the dev_t size is checked.
    func setSamplingDevice(
        _ request: WaylandRequest<ZwpLinuxBufferParamsV1Server>, device: WaylandArrayView
    ) {
        guard device.byteCount == MemoryLayout<dev_t>.size else {
            request.postError(.invalidDevTSize, message: "device is not a dev_t")
            return
        }
    }

    // add(fd, plane_idx, offset, stride, modifier_hi, modifier_lo)
    func add(
        _ request: WaylandRequest<ZwpLinuxBufferParamsV1Server>,
        fd: consuming WaylandOwnedFileDescriptor, plane_idx planeIdx: UInt32,
        offset: UInt32, stride: UInt32, modifier_hi modHi: UInt32, modifier_lo modLo: UInt32
    ) {
        guard planeIdx < 4 else {
            request.postError(.planeIdx, message: "plane index out of range")
            return
        }
        guard planes[Int(planeIdx)] == nil else {
            request.postError(.planeSet, message: "plane already set")
            return
        }
        let incomingModifier = (UInt64(modHi) << 32) | UInt64(modLo)
        do {
            try DmabufLayoutValidator.validateModifier(
                current: modifier, incoming: incomingModifier)
        } catch {
            request.postError(
                .invalidFormat,
                message: "all planes must use the same modifier")
            return
        }
        modifier = incomingModifier
        planes[Int(planeIdx)] = DmabufPlane(
            consumingFd: fd.take(), offset: offset, stride: stride)
    }

    // create(width, height, format, flags): async — created or failed.
    func create(
        _ request: WaylandRequest<ZwpLinuxBufferParamsV1Server>, width: Int32, height: Int32,
        format: UInt32, flags: ZwpLinuxBufferParamsV1Flags
    ) {
        guard let manager = manager else { return }
        guard
            var attrs = assemble(
                width: width, height: height, format: format,
                flags: flags.rawValue)
        else {
            return  // protocol error already posted
        }
        planes = [:]  // fds transferred into the buffer
        guard manager.importDmabuf(&attrs) else {
            self.resource.sendFailed()
            return
        }
        _ = resource.createCreated(
            owner: { handle in
                DmabufBuffer(resource: handle, attrs: attrs)
            })
    }

    // create_immed(buffer_id, width, height, format, flags): synchronous.
    func createImmed(
        _ request: WaylandRequest<ZwpLinuxBufferParamsV1Server>,
        buffer_id bufferId: WlNewId<WlBufferServer>,
        width: Int32, height: Int32, format: UInt32, flags: ZwpLinuxBufferParamsV1Flags
    ) {
        guard let manager = manager else { return }
        guard
            var attrs = assemble(
                width: width, height: height, format: format,
                flags: flags.rawValue)
        else {
            return
        }
        planes = [:]
        guard manager.importDmabuf(&attrs) else {
            request.postError(
                .invalidWlBuffer,
                message: "dmabuf import failed")
            return
        }
        _ = bufferId.create { handle in
            DmabufBuffer(resource: handle, attrs: attrs)
        }
    }
}

/// A dmabuf-backed wl_buffer (Rule 9). Owns its plane fds; closes them when the
/// client destroys the buffer. The live surface importer reads its validated attrs.
final class DmabufBuffer {
    let resource: WaylandResourceHandle<WlBufferServer>
    let attrs: DmabufAttrs
    /// Diagnose reuse while an earlier synchronized attachment still has readers.
    weak var lastUse: SurfaceBufferUse?
    init(resource: WaylandResourceHandle<WlBufferServer>, attrs: DmabufAttrs) {
        self.resource = resource
        self.attrs = attrs
    }

}

@MainActor
private final class DmabufFeedback {
    let resource: WaylandResourceHandle<ZwpLinuxDmabufFeedbackV1Server>
    /// The surface a surface feedback describes; nil for default feedback.
    let surfaceObjectID: UInt32?
    /// The scanout tranche last sent, so a refresh resends only on change.
    var scanoutTranche: DmabufScanoutTranche?

    init(
        resource: WaylandResourceHandle<ZwpLinuxDmabufFeedbackV1Server>,
        surfaceObjectID: UInt32?
    ) {
        self.resource = resource
        self.surfaceObjectID = surfaceObjectID
    }
}

@MainActor
private struct WeakDmabufFeedback {
    weak var feedback: DmabufFeedback?
}

// MARK: - little-endian + wl_array helpers

private func appendLE16(_ out: inout [UInt8], _ v: UInt16) {
    out.append(UInt8(v & 0xff))
    out.append(UInt8((v >> 8) & 0xff))
}
private func appendLE32(_ out: inout [UInt8], _ v: UInt32) {
    for i in 0..<4 { out.append(UInt8((v >> (8 * i)) & 0xff)) }
}
private func appendLE64(_ out: inout [UInt8], _ v: UInt64) {
    for i in 0..<8 { out.append(UInt8((v >> (8 * UInt64(i))) & 0xff)) }
}
