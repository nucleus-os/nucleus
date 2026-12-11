// zwlr_screencopy_manager_v1 on the router. Lets a privileged client capture an
// output (or a region of it) into a wl_buffer it provides — screenshots, screen
// recording, remote desktop. The router owns the frame handshake (advertise the
// required buffer, accept a copy, report flags + timing or failure); the render
// side (delegate) supplies the capture geometry/format and performs the copy.
//
// Capture advertises the buffer params,
// the client allocates a matching wl_buffer and calls copy/copy_with_damage, and
// the compositor fills it and reports ready (or failed).

import NucleusRenderModel
import WaylandProtocolTypes
import WaylandServer
import WaylandServerC
import WaylandServerDispatch

/// Buffer the client must allocate to receive a capture.
struct ScreencopyParams {
    var shmFormat: UInt32  // wl_shm.format
    var width: UInt32
    var height: UInt32
    var stride: UInt32
    var drmFourcc: UInt32  // for the linux_dmabuf advertisement (v3+)
}

/// Immutable geometry advertised for one frame and reused for its eventual
/// copy. `sourceRegion` is in output pixels; nil means the full output.
struct ScreencopyConfiguration {
    let params: ScreencopyParams
    let sourceRegion: WlRect?
}

/// Result of filling a client buffer with the capture.
struct ScreencopyResult {
    var ok: Bool
    var tvSecHi: UInt32
    var tvSecLo: UInt32
    var tvNsec: UInt32
    var flags: UInt32  // zwlr_screencopy_frame_v1.flags (y_invert = 1)
    /// What the copy held, which the next copy reports damage since.
    var mark: OutputCaptureMark? = nil
    /// What changed since the previous copy, in buffer pixels; nil for the
    /// whole buffer.
    var damage: [WlRect]? = nil
}

/// The render seam. params advertises the buffer for an output/region (nil =
/// uncapturable → failed); capture fills the client buffer and reports
/// timing, flags, and damage since `previous`. A copy with damage waits for
/// a frame that changes the output.
@MainActor
protocol ScreencopyDelegate: AnyObject {
    func screencopyConfiguration(
        output: WlOutput?, region: WlRect?
    ) -> ScreencopyConfiguration?
    func screencopyCapture(
        output: WlOutput?, configuration: ScreencopyConfiguration,
        overlayCursor: Bool,
        buffer: WaylandResourceReference<WlBufferServer>,
        withDamage: Bool,
        previous: OutputCaptureMark?,
        completion: @escaping @MainActor (ScreencopyResult) -> Void
    ) -> UInt64?
    func screencopyCancelCapture(_ requestID: UInt64)
}
@MainActor
final class ScreencopyManager {
    weak var delegate: (any ScreencopyDelegate)?
    private var admittedByClient: [WaylandClientID: Int] = [:]
    private var admittedByOutput: [UInt64: Int] = [:]
    private var admittedTotal = 0
    private static let maximumCapturesPerClient = 8
    private static let maximumCapturesPerOutput = 8
    private static let maximumCapturesGlobal = 32

    fileprivate func configuration(
        output: WlOutput?, region: WlRect?
    ) -> ScreencopyConfiguration? {
        delegate?.screencopyConfiguration(
            output: output, region: region)
    }
    fileprivate func capture(
        output: WlOutput?, configuration: ScreencopyConfiguration,
        overlayCursor: Bool,
        buffer: WaylandResourceReference<WlBufferServer>,
        withDamage: Bool,
        previous: OutputCaptureMark?,
        completion: @escaping @MainActor (ScreencopyResult) -> Void
    ) -> UInt64? {
        delegate?.screencopyCapture(
            output: output, configuration: configuration,
            overlayCursor: overlayCursor,
            buffer: buffer, withDamage: withDamage, previous: previous,
            completion: completion)
    }

    fileprivate func enqueue(_ frame: ScreencopyFrame, output: WlOutput) {
        let outputID = output.outputId
        guard outputID != 0 else {
            frame.failQueuedCopy()
            return
        }
        guard admit(clientKey: frame.clientKey, outputID: outputID) else {
            frame.failQueuedCopy()
            return
        }
        frame.holdAdmission(outputID: outputID)
        // The copy is of the output's next frame, which it asks for.
        frame.startCopy()
    }

    private func admit(clientKey: WaylandClientID, outputID: UInt64) -> Bool {
        guard admittedTotal < Self.maximumCapturesGlobal,
            admittedByClient[clientKey, default: 0]
                < Self.maximumCapturesPerClient,
            admittedByOutput[outputID, default: 0]
                < Self.maximumCapturesPerOutput
        else { return false }
        admittedTotal += 1
        admittedByClient[clientKey, default: 0] += 1
        admittedByOutput[outputID, default: 0] += 1
        return true
    }

    fileprivate func releaseAdmission(
        clientKey: WaylandClientID, outputID: UInt64
    ) {
        guard admittedTotal > 0 else { return }
        admittedTotal -= 1
        if let count = admittedByClient[clientKey] {
            admittedByClient[clientKey] = count > 1 ? count - 1 : nil
        }
        if let count = admittedByOutput[outputID] {
            admittedByOutput[outputID] = count > 1 ? count - 1 : nil
        }
    }

    fileprivate func makeFrame(
        frame frameId: WlNewId<ZwlrScreencopyFrameV1Server>,
        binding: ScreencopyBinding,
        output outputObj: WlOutput?,
        region: WlRect?, overlayCursor: Bool
    ) {
        let version = frameId.version
        let clientID = frameId.clientID
        _ = frameId.create(
            owner: { handle in
                ScreencopyFrame(
                    resource: handle,
                    manager: self,
                    binding: binding,
                    output: outputObj,
                    clientKey: clientID,
                    overlayCursor: overlayCursor,
                    version: version)
            },
            installed: { frame in
                guard
                    let configuration = self.configuration(
                        output: outputObj, region: region)
                else {
                    frame.resource.sendFailed()
                    return
                }
                frame.configuration = configuration
                let p = configuration.params
                frame.resource.sendBuffer(
                    format: WlShmFormat(rawValue: p.shmFormat),
                    width: p.width, height: p.height, stride: p.stride)
                if frame.resource.supportsLinuxDmabuf {
                    frame.resource.sendLinuxDmabuf(
                        format: p.drmFourcc,
                        width: p.width, height: p.height)
                    frame.resource.sendBufferDone()
                }
            })
    }
}

/// One client's bound manager, whose copies report damage since the copy
/// before them.
@MainActor
final class ScreencopyBinding {
    private let manager: ScreencopyManager
    /// What each output's last copy held.
    fileprivate var marks: [UInt64: OutputCaptureMark] = [:]

    init(manager: ScreencopyManager) {
        self.manager = manager
    }
}

extension ScreencopyBinding: ZwlrScreencopyManagerV1Requests {
    // capture_output(frame, overlay_cursor, output)
    func captureOutput(
        _ request: WaylandRequest<ZwlrScreencopyManagerV1Server>,
        frame: WlNewId<ZwlrScreencopyFrameV1Server>,
        overlay_cursor: Int32,
        output: WaylandBorrowedObject<WlOutputServer>
    ) {
        manager.makeFrame(
            frame: frame,
            binding: self,
            output: output.output,
            region: nil,
            overlayCursor: overlay_cursor != 0)
    }

    // capture_output_region(frame, overlay_cursor, output, x, y, width, height)
    func captureOutputRegion(
        _ request: WaylandRequest<ZwlrScreencopyManagerV1Server>,
        frame: WlNewId<ZwlrScreencopyFrameV1Server>,
        overlay_cursor: Int32,
        output: WaylandBorrowedObject<WlOutputServer>,
        x: Int32,
        y: Int32,
        width: Int32,
        height: Int32
    ) {
        manager.makeFrame(
            frame: frame,
            binding: self,
            output: output.output,
            region: WlRect(
                x: x, y: y, width: width, height: height),
            overlayCursor: overlay_cursor != 0)
    }
}

/// zwlr_screencopy_frame_v1 owner (Rule 9). One copy per frame.
@MainActor
@safe final class ScreencopyFrame {
    private final class CaptureCallState {
        var hasReturned = false
        var inlineResult: ScreencopyResult?
    }

    private weak var manager: ScreencopyManager?
    private weak var binding: ScreencopyBinding?
    private weak var output: WlOutput?
    fileprivate let clientKey: WaylandClientID
    private let overlayCursor: Bool
    private let version: Int32
    fileprivate let resource: WaylandResourceHandle<ZwlrScreencopyFrameV1Server>
    fileprivate var configuration: ScreencopyConfiguration?
    private var used = false
    private var pendingBuffer: WaylandResourceReference<WlBufferServer>?
    private var pendingWithDamage = false
    private var pendingCaptureID: UInt64?
    private var captureGeneration: UInt64 = 0
    private var activeCaptureGeneration: UInt64?
    private var admittedOutputID: UInt64?

    init(
        resource: WaylandResourceHandle<ZwlrScreencopyFrameV1Server>,
        manager: ScreencopyManager, binding: ScreencopyBinding, output: WlOutput?,
        clientKey: WaylandClientID, overlayCursor: Bool, version: Int32
    ) {
        self.resource = resource
        self.manager = manager
        self.binding = binding
        self.output = output
        self.clientKey = clientKey
        self.overlayCursor = overlayCursor
        self.version = version
    }

    isolated deinit {
        if let pendingCaptureID {
            manager?.delegate?.screencopyCancelCapture(pendingCaptureID)
        }
        releaseAdmission()
    }
    /// Whether the client's attached wl_buffer matches the advertised capture params.
    /// shm buffers are validated by format/width/height/stride; dmabuf buffers by
    /// fourcc/width/height. An unrecognized buffer type fails validation (→ invalid_buffer).
    private func bufferMatchesParams(
        _ buffer: WaylandResourceReference<WlBufferServer>,
        _ p: ScreencopyParams
    ) -> Bool {
        if let shm = buffer.shmMetadata {
            return shm.format == p.shmFormat
                && UInt32(shm.width) == p.width
                && UInt32(shm.height) == p.height
                && UInt32(shm.stride) == p.stride
        }
        if let dmabuf = buffer.retainedSemanticOwner(
            as: DmabufBuffer.self)
        {
            return dmabuf.attrs.format == p.drmFourcc
                && UInt32(bitPattern: dmabuf.attrs.width) == p.width
                && UInt32(bitPattern: dmabuf.attrs.height) == p.height
        }
        return false
    }

    private func performCopy(
        buffer: WaylandBorrowedObject<WlBufferServer>?,
        withDamage: Bool
    ) {
        guard !used else {
            resource.postError(.alreadyUsed, message: "frame already used")
            return
        }
        guard let buffer else {
            resource.postError(.invalidBuffer, message: "invalid buffer")
            return
        }
        // Validate the attached buffer against the advertised params before capture:
        // a format/size/stride mismatch is invalid_buffer (value 1), and rejecting it
        // here prevents an out-of-bounds readback into an undersized client buffer.
        guard let configuration else {
            resource.sendFailed()
            return
        }
        let semanticOwner = buffer.owner(as: DmabufBuffer.self)
        guard
            let bufferReference = buffer.retainedReference(
                retaining: semanticOwner)
        else {
            resource.sendFailed()
            return
        }
        if !bufferMatchesParams(
            bufferReference,
            configuration.params)
        {
            resource.postError(
                .invalidBuffer,
                message: "buffer does not match advertised format/size")
            return
        }
        used = true
        pendingBuffer = bufferReference
        pendingWithDamage = withDamage
        guard let manager, let output else {
            failQueuedCopy()
            return
        }
        manager.enqueue(self, output: output)
    }

    fileprivate func holdAdmission(outputID: UInt64) {
        precondition(admittedOutputID == nil)
        admittedOutputID = outputID
    }

    private func releaseAdmission() {
        guard let outputID = admittedOutputID else { return }
        admittedOutputID = nil
        manager?.releaseAdmission(
            clientKey: clientKey, outputID: outputID)
    }

    fileprivate func startCopy() {
        guard resource.isLive,
            let buffer = pendingBuffer,
            let configuration
        else {
            releaseAdmission()
            pendingBuffer = nil
            return
        }
        let withDamage = pendingWithDamage
        captureGeneration &+= 1
        precondition(
            captureGeneration != 0,
            "screencopy capture generation exhausted")
        let generation = captureGeneration
        activeCaptureGeneration = generation
        let callState = CaptureCallState()
        let outputID = output?.outputId ?? 0
        let requestID = manager?.capture(
            output: output, configuration: configuration,
            overlayCursor: overlayCursor,
            buffer: buffer,
            withDamage: withDamage,
            previous: binding?.marks[outputID],
            completion: { [weak self] result in
                guard callState.hasReturned else {
                    callState.inlineResult = result
                    return
                }
                self?.finishQueuedCopy(
                    result: result,
                    withDamage: withDamage,
                    generation: generation)
            })
        callState.hasReturned = true
        if let inlineResult = callState.inlineResult {
            finishQueuedCopy(
                result: inlineResult,
                withDamage: withDamage,
                generation: generation)
            return
        }
        guard let requestID else {
            failQueuedCopy()
            return
        }
        guard activeCaptureGeneration == generation else { return }
        pendingCaptureID = requestID
    }

    private func finishQueuedCopy(
        result: ScreencopyResult,
        withDamage: Bool,
        generation: UInt64
    ) {
        guard activeCaptureGeneration == generation else { return }
        activeCaptureGeneration = nil
        pendingCaptureID = nil
        releaseAdmission()
        guard resource.isLive,
            pendingBuffer?.isLive == true
        else {
            pendingBuffer = nil
            return
        }
        pendingBuffer = nil
        guard result.ok else {
            resource.sendFailed()
            return
        }
        if let mark = result.mark, let outputID = output?.outputId {
            binding?.marks[outputID] = mark
        }
        resource.sendFlags(
            flags: ZwlrScreencopyFrameV1Flags(rawValue: result.flags))
        if withDamage, let p = configuration?.params {
            // A copy that waited for a change reports one; an empty damage
            // (a cursor's image changing in place) reports the whole buffer.
            let damage = result.damage.flatMap { $0.isEmpty ? nil : $0 }
            for rect in damage
                ?? [WlRect(x: 0, y: 0, width: Int32(p.width), height: Int32(p.height))]
            {
                resource.sendDamage(
                    x: UInt32(rect.x), y: UInt32(rect.y), width: UInt32(rect.width),
                    height: UInt32(rect.height))
            }
        }
        resource.sendReady(
            tv_sec_hi: result.tvSecHi,
            tv_sec_lo: result.tvSecLo,
            tv_nsec: result.tvNsec)
    }

    fileprivate func failQueuedCopy() {
        activeCaptureGeneration = nil
        if let pendingCaptureID {
            manager?.delegate?.screencopyCancelCapture(pendingCaptureID)
            self.pendingCaptureID = nil
        }
        releaseAdmission()
        pendingBuffer = nil
        resource.sendFailed()
    }
}

extension ScreencopyFrame: ZwlrScreencopyFrameV1Requests {
    func copy(
        _ request: WaylandRequest<ZwlrScreencopyFrameV1Server>,
        buffer: WaylandBorrowedObject<WlBufferServer>
    ) {
        performCopy(buffer: buffer, withDamage: false)
    }
    func copyWithDamage(
        _ request: WaylandRequest<ZwlrScreencopyFrameV1Server>,
        buffer: WaylandBorrowedObject<WlBufferServer>
    ) {
        performCopy(buffer: buffer, withDamage: true)
    }
}
