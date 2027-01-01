internal import BitmeadowGraphics
// Swift DrmOutput aggregate.
//
// The owner that composes the DRM mechanisms into one per-output unit:
// the borrowed DRM device fd, the connector/CRTC/plane pipeline ids + mode blob,
// the discovered atomic property group, VRR/recovery/telemetry policy,
// presentation-timing + frame queues, gamma + cursor, and the pending commit. It
// owns the atomic commit *assembly* — the property set a scanout/modeset commit
// submits, built through
// AtomicRequestBuilder — plus page-flip arming, explicit retirement, and
// recovery-state orchestration.

import Drm
import Glibc
import CompositorDrmC
internal import Renderer

/// The cursor-plane state one commit programs: the framebuffer to scan out and its
/// placement. A nil placement (or `fbId == 0`) clears the plane — the pointer is off
/// this output or no cursor image is loaded.
struct CursorCommitState: Sendable, Equatable {
    var fbId: UInt32
    var placement: CursorPlacement?
}

/// A real cursor update carries the reservation for the framebuffer it
/// names. Atomic state construction only needs the property values.
enum DrmCursorCommit {
    case hidden
    case visible(fbId: UInt32, placement: CursorPlacement, reservation: AnyObject)

    var state: CursorCommitState? {
        guard case .visible(let fbId, let placement, _) = self else { return nil }
        return CursorCommitState(fbId: fbId, placement: placement)
    }

    var reservation: AnyObject? {
        guard case .visible(_, _, let reservation) = self else { return nil }
        return reservation
    }
}

/// Complete desired KMS state for one output pipeline. Every modeset, scanout,
/// and retirement request flows through this vocabulary so a transition cannot
/// accidentally omit a connector, CRTC, or plane property that belongs to the
/// state being requested.
enum DrmAtomicOutputState: Sendable, Equatable {
    struct Active: Sendable, Equatable {
        var framebufferID: UInt32
        var inFenceFD: Int32 = -1
        var vrrEnabled: Bool
        var cursor: CursorCommitState?
        /// The framebuffer the CRTC's writeback connector writes this frame
        /// into, and where the commit puts its out-fence.
        var writeback: WritebackRequest? = nil
        /// What the primary plane's color pipeline converts the framebuffer
        /// with; nil bypasses it.
        var planeColor: DrmPlaneColorSolution? = nil
        /// What the overlay plane shows over the framebuffer; nil turns it
        /// off.
        var overlay: DrmOverlayPlane.State? = nil
    }

    struct WritebackRequest: Sendable, Equatable {
        var framebufferID: UInt32
        var outFencePointer: UInt64
    }

    case disabled
    case active(Active)
}

/// The complete userspace view of one output's kernel scanout ownership.
///
/// `drainingPageFlip` and `drainingReady` are presentation barriers: once
/// retirement starts, no later render turn can submit another framebuffer for
/// this topology generation. Scanout owners remain retained until a blocking
/// disable succeeds or the presenter is released.
enum DrmOutputLifecycleState: Sendable, Equatable {
    case disabled
    case active
    case pageFlipPending
    case drainingPageFlip
    case drainingReady

    var admitsScanoutCommit: Bool {
        switch self {
        case .disabled, .active:
            true
        case .pageFlipPending, .drainingPageFlip, .drainingReady:
            false
        }
    }

    var hasPendingPageFlip: Bool {
        self == .pageFlipPending || self == .drainingPageFlip
    }

    var kernelScanoutActive: Bool {
        switch self {
        case .active, .pageFlipPending, .drainingPageFlip, .drainingReady:
            true
        case .disabled:
            false
        }
    }
}

enum DrmRetirementCommitResult: Sendable, Equatable {
    case accepted
    case rejected(errno: Int32)
}

final class DrmOutput {
    /// The primary node it commits on, retained so its property blobs are
    /// destroyed before the descriptor closes.
    let device: DrmDeviceLifetime
    var deviceFd: Int32 { device.fileDescriptor }
    let connectorId: UInt32
    let crtcId: UInt32
    let planeId: UInt32
    /// The cursor plane's object id (0 when the pipeline has no cursor plane). Needed
    /// for the cursor plane's atomic state; the property ids are in `cursorProps`.
    let cursorPlaneId: UInt32
    var modeBlobId: UInt32
    /// The `HDR_OUTPUT_METADATA` blob this output owns and signals in
    /// HDR10; 0 in SDR.
    let hdrMetadataBlobId: UInt32
    let width: UInt32
    let height: UInt32

    let props: AtomicProps
    var supportsInFence: Bool { props.primaryPlaneProps.inFenceFd != 0 }
    /// The CRTC's writeback connector, bound to it in every full commit so a
    /// capture needs no modeset; nil when the device has none.
    let writeback: WritebackConnector?
    let cursorProps: CursorPlaneProps
    /// The primary plane's color pipelines; nil when it has none.
    let colorPipelines: DrmPlaneColorPipelines?
    /// The blobs the current plane-color solution commits with, destroyed
    /// before the device closes.
    private var planeColorBlobs: DrmPlaneColorBlobs?
    /// Nil where the output has no overlay plane.
    let overlayPlane: DrmOverlayPlane?
    private var overlayColorBlobs: DrmPlaneColorBlobs?

    var vrr: VrrState
    var recovery = RecoveryState()
    var telemetry = FrameTelemetry()

    // A newly discovered pipeline has not yet committed this owner's MODE_ID and
    // framebuffer. The first scanout must be an ALLOW_MODESET commit even if the
    // firmware or previous compositor happened to leave the CRTC active.
    private(set) var lifecycleState: DrmOutputLifecycleState = .disabled
    var active: Bool { lifecycleState.kernelScanoutActive }
    var pageFlipPending: Bool { lifecycleState.hasPendingPageFlip }

    private let commitIDs: DrmCommitIDs
    private(set) var pendingCookie: UInt64?

    /// The scanout buffers the kernel currently owns: `frontScanout` is latched
    /// and displayed, `pendingScanout` was submitted and awaits its page-flip.
    /// Held as opaque references so this DRM layer stays decoupled from the
    /// renderer's slot type — their sole job is to keep the framebuffer (and its
    /// GBM BO / Vulkan image) alive for exactly as long as the CRTC scans it,
    /// independent of the render pool's lifetime. Without this, a buffer rotated
    /// out of the render ring (or a dropped output binding) could destroy a
    /// framebuffer the kernel is still scanning out.
    private var frontScanout: AnyObject?
    private var pendingScanout: AnyObject?
    private var frontCursor: AnyObject?
    private var pendingCursor: AnyObject?
    /// Whether the commit awaiting its flip carries the cursor plane alone,
    /// leaving the front framebuffer scanned out.
    private var pendingCursorOnly = false

    init(
        device: DrmDeviceLifetime,
        connectorId: UInt32,
        crtcId: UInt32,
        planeId: UInt32,
        cursorPlaneId: UInt32 = 0,
        modeBlobId: UInt32,
        width: UInt32,
        height: UInt32,
        props: AtomicProps,
        cursorProps: CursorPlaneProps = CursorPlaneProps(),
        colorPipelines: DrmPlaneColorPipelines? = nil,
        overlayPlane: DrmOverlayPlane? = nil,
        writeback: WritebackConnector? = nil,
        vrrCapable: Bool = false,
        adaptiveSync: Bool? = nil,
        hdrMetadataBlobId: UInt32 = 0,
        commitIDs: DrmCommitIDs = DrmCommitIDs()
    ) {
        self.device = device
        self.hdrMetadataBlobId = hdrMetadataBlobId
        self.writeback = writeback
        self.connectorId = connectorId
        self.crtcId = crtcId
        self.planeId = planeId
        self.cursorPlaneId = cursorPlaneId
        self.modeBlobId = modeBlobId
        self.width = width
        self.height = height
        self.props = props
        self.cursorProps = cursorProps
        self.colorPipelines = colorPipelines
        self.overlayPlane = overlayPlane
        self.vrr = VrrState(capable: vrrCapable, adaptiveSync: adaptiveSync)
        self.commitIDs = commitIDs
    }

    /// The KMS MODE_ID property blob (`drmModeCreatePropertyBlob`) is owned for this
    /// output's lifetime and freed when the aggregate is dropped — on binding
    /// teardown/shutdown and on re-enumerate overwrite. Sole owner, so no double-free.
    deinit {
        // Destroy the MODE_ID blob this output owns; sole owner, so no
        // double-free.
        if modeBlobId != 0 { _ = drmModeDestroyPropertyBlob(deviceFd, modeBlobId) }
        planeColorBlobs?.release()
        overlayColorBlobs?.release()
        if hdrMetadataBlobId != 0 {
            _ = drmModeDestroyPropertyBlob(deviceFd, hdrMetadataBlobId)
        }
    }

    /// Discover the pipeline's atomic + cursor property ids live, then build the
    /// aggregate. Returns nil if the required scanout props are absent.
    static func discover(
        device: DrmDeviceLifetime,
        connectorId: UInt32,
        crtcId: UInt32,
        planeId: UInt32,
        cursorPlaneId: UInt32,
        overlayPlaneId: UInt32 = 0,
        modeBlobId: UInt32,
        width: UInt32,
        height: UInt32,
        vrrCapable: Bool = false,
        adaptiveSync: Bool? = nil,
        hdr: HDRSignal? = nil,
        commitIDs: DrmCommitIDs
    ) -> DrmOutput? {
        let props = AtomicPropsDiscovery.discover(
            fd: device.fileDescriptor, connectorId: connectorId, crtcId: crtcId, planeId: planeId)
        guard props.hasRequired else { return nil }
        // An HDR request the connector cannot signal leaves the blob 0,
        // which the caller reports.
        var hdrBlob: UInt32 = 0
        if let hdr, props.connHdrOutputMetadata != 0, props.colorspaceBT2020 != nil {
            hdrBlob = OutputColorSignal.createHDRMetadataBlob(fd: device.fileDescriptor, hdr)
        }
        let cursor =
            cursorPlaneId != 0
            ? CursorPlaneProps.discover(fd: device.fileDescriptor, planeId: cursorPlaneId)
            : CursorPlaneProps()
        func pipelines(_ plane: UInt32) -> DrmPlaneColorPipelines? {
            guard
                var planes = DrmColorPipelineDiscovery.discover(
                    fd: device.fileDescriptor, planeId: plane)
            else { return nil }
            planes.hasOutputCurve = props.crtcOutputCurve != nil
            return planes
        }
        func entries(_ plane: UInt32) -> [DrmPropertyEntry] {
            plane == 0
                ? []
                : DrmProperties.enumerate(
                    fd: device.fileDescriptor, objectId: plane, kind: .plane)
        }
        return DrmOutput(
            device: device, connectorId: connectorId, crtcId: crtcId, planeId: planeId,
            cursorPlaneId: cursorPlaneId, modeBlobId: modeBlobId, width: width, height: height,
            props: props, cursorProps: cursor,
            colorPipelines: pipelines(planeId),
            overlayPlane: overlayPlaneId == 0
                ? nil
                : DrmOverlayPlane.make(
                    planeId: overlayPlaneId, plane: entries(overlayPlaneId),
                    primary: entries(planeId), cursor: entries(cursorPlaneId),
                    colorPipelines: pipelines(overlayPlaneId)),
            writeback: WritebackConnector.find(fd: device.fileDescriptor, crtcId: crtcId),
            vrrCapable: vrrCapable,
            adaptiveSync: adaptiveSync,
            hdrMetadataBlobId: hdrBlob,
            commitIDs: commitIDs)
    }

    // MARK: - Commit assembly

    private func addPrimaryBuffer(
        into builder: inout AtomicRequestBuilder, fbId: UInt32, inFenceFd: Int32
    ) {
        let p = props.primaryPlaneProps
        builder.add(
            objectId: planeId, propertyId: p.fbId, value: UInt64(fbId), label: "plane.FB_ID")
        if p.inFenceFd != 0, inFenceFd >= 0 {
            builder.add(
                objectId: planeId, propertyId: p.inFenceFd,
                value: UInt64(UInt32(bitPattern: inFenceFd)), label: "plane.IN_FENCE_FD")
        }
    }

    /// Populate the primary-plane state for a full-output scanout. Mirrors
    /// `KmsAtomicState.addPlaneState` (FB/CRTC ids, zeroed source origin, 16.16
    /// source size, full-output CRTC rect). A YCbCr framebuffer sets what the
    /// plane decodes it by, and any other an optional full COLOR_RANGE.
    private func addFullPlaneState(
        into builder: inout AtomicRequestBuilder, fbId: UInt32, inFenceFd: Int32 = -1,
        decoding: DrmDecodingProperties.Setting?
    ) {
        let p = props.primaryPlaneProps
        addPrimaryBuffer(into: &builder, fbId: fbId, inFenceFd: inFenceFd)
        builder.add(
            objectId: planeId, propertyId: p.crtcId, value: UInt64(crtcId), label: "plane.CRTC_ID")
        builder.add(objectId: planeId, propertyId: p.srcX, value: 0, label: "plane.SRC_X")
        builder.add(objectId: planeId, propertyId: p.srcY, value: 0, label: "plane.SRC_Y")
        builder.add(
            objectId: planeId, propertyId: p.srcW, value: UInt64(width) << 16, label: "plane.SRC_W")
        builder.add(
            objectId: planeId, propertyId: p.srcH, value: UInt64(height) << 16, label: "plane.SRC_H"
        )
        builder.add(objectId: planeId, propertyId: p.crtcX, value: 0, label: "plane.CRTC_X")
        builder.add(objectId: planeId, propertyId: p.crtcY, value: 0, label: "plane.CRTC_Y")
        builder.add(
            objectId: planeId, propertyId: p.crtcW, value: UInt64(width), label: "plane.CRTC_W")
        builder.add(
            objectId: planeId, propertyId: p.crtcH, value: UInt64(height), label: "plane.CRTC_H")
        if let decoding {
            builder.add(
                objectId: planeId, propertyId: decoding.encodingProperty,
                value: decoding.encoding, label: "plane.COLOR_ENCODING")
            builder.add(
                objectId: planeId, propertyId: decoding.rangeProperty, value: decoding.range,
                label: "plane.COLOR_RANGE")
        } else if p.colorRange != 0 {
            builder.add(
                objectId: planeId, propertyId: p.colorRange, value: 1, label: "plane.COLOR_RANGE")
        }
    }

    /// Populate the cursor plane's atomic state, or clear it (FB_ID/CRTC_ID = 0) when
    /// `cursor` is nil / off-output / has no image. No-op when the pipeline has no
    /// cursor plane. The plane presents its full BO extent (image packed top-left);
    /// the placement carries the hotspot-adjusted, scaled CRTC position (signed
    /// CRTC_X/Y when the cursor overhangs the top/left edge).
    private func addCursorPlaneState(
        into builder: inout AtomicRequestBuilder, cursor: CursorCommitState?
    ) {
        guard cursorPlaneId != 0, cursorProps.fbId != 0 else { return }
        let c = cursorProps
        if let cursor, cursor.fbId != 0, let p = cursor.placement {
            builder.add(
                objectId: cursorPlaneId, propertyId: c.fbId, value: UInt64(cursor.fbId),
                label: "cursor.FB_ID")
            builder.add(
                objectId: cursorPlaneId, propertyId: c.crtcId, value: UInt64(crtcId),
                label: "cursor.CRTC_ID")
            if c.srcX != 0 {
                builder.add(
                    objectId: cursorPlaneId, propertyId: c.srcX, value: 0, label: "cursor.SRC_X")
            }
            if c.srcY != 0 {
                builder.add(
                    objectId: cursorPlaneId, propertyId: c.srcY, value: 0, label: "cursor.SRC_Y")
            }
            builder.add(
                objectId: cursorPlaneId, propertyId: c.srcW, value: p.srcW, label: "cursor.SRC_W")
            builder.add(
                objectId: cursorPlaneId, propertyId: c.srcH, value: p.srcH, label: "cursor.SRC_H")
            builder.add(
                objectId: cursorPlaneId, propertyId: c.crtcX, value: UInt64(bitPattern: p.crtcX),
                label: "cursor.CRTC_X")
            builder.add(
                objectId: cursorPlaneId, propertyId: c.crtcY, value: UInt64(bitPattern: p.crtcY),
                label: "cursor.CRTC_Y")
            builder.add(
                objectId: cursorPlaneId, propertyId: c.crtcW, value: UInt64(p.crtcW),
                label: "cursor.CRTC_W")
            builder.add(
                objectId: cursorPlaneId, propertyId: c.crtcH, value: UInt64(p.crtcH),
                label: "cursor.CRTC_H")
        } else {
            builder.add(
                objectId: cursorPlaneId, propertyId: c.fbId, value: 0, label: "cursor.FB_ID")
            builder.add(
                objectId: cursorPlaneId, propertyId: c.crtcId, value: 0, label: "cursor.CRTC_ID")
        }
    }

    /// Emit one complete desired output state. This is the sole connector/CRTC/
    /// plane property assembly path for presentation and retirement.
    @discardableResult
    func addAtomicState(
        _ state: DrmAtomicOutputState,
        into builder: inout AtomicRequestBuilder
    ) -> Bool {
        guard props.hasRequired else { return false }
        switch state {
        case .disabled:
            builder.add(
                objectId: connectorId, propertyId: props.connCrtcId,
                value: 0, label: "connector.CRTC_ID")
            builder.add(
                objectId: crtcId, propertyId: props.crtcActive,
                value: 0, label: "crtc.ACTIVE")
            builder.add(
                objectId: crtcId, propertyId: props.crtcModeId,
                value: 0, label: "crtc.MODE_ID")
            let plane = props.primaryPlaneProps
            builder.add(
                objectId: planeId, propertyId: plane.fbId,
                value: 0, label: "plane.FB_ID")
            builder.add(
                objectId: planeId, propertyId: plane.crtcId,
                value: 0, label: "plane.CRTC_ID")
            if let colorPipelines {
                _ = colorPipelines.add(
                    nil, blobs: blobs(), plane: planeId, into: &builder)
            }
            _ = overlayPlane?.add(nil, crtc: crtcId, blobs: overlayBlobs, into: &builder)
            props.crtcOutputCurve?.add(nil, blob: 0, crtc: crtcId, into: &builder)
            addCursorPlaneState(into: &builder, cursor: nil)
            if let writeback {
                builder.add(
                    objectId: writeback.connectorId, propertyId: writeback.crtcIdProperty,
                    value: 0, label: "writeback.CRTC_ID")
            }
            addOptionalAtomicProperty(
                into: &builder, objectId: crtcId,
                propertyId: props.crtcVrrEnabled,
                value: 0, label: "crtc.VRR_ENABLED")
            addOptionalAtomicProperty(
                into: &builder, objectId: crtcId,
                propertyId: props.crtcGammaLut,
                value: 0, label: "crtc.GAMMA_LUT")
            addOptionalAtomicProperty(
                into: &builder, objectId: crtcId,
                propertyId: props.crtcDegammaLut,
                value: 0, label: "crtc.DEGAMMA_LUT")
            addOptionalAtomicProperty(
                into: &builder, objectId: crtcId,
                propertyId: props.crtcCtm,
                value: 0, label: "crtc.CTM")
        case .active(let active):
            builder.add(
                objectId: connectorId, propertyId: props.connCrtcId,
                value: UInt64(crtcId), label: "connector.CRTC_ID")
            builder.add(
                objectId: crtcId, propertyId: props.crtcActive,
                value: 1, label: "crtc.ACTIVE")
            builder.add(
                objectId: crtcId, propertyId: props.crtcModeId,
                value: UInt64(modeBlobId), label: "crtc.MODE_ID")
            addFullPlaneState(
                into: &builder,
                fbId: active.framebufferID,
                inFenceFd: active.inFenceFD,
                decoding: active.planeColor?.decoding)
            if let colorPipelines {
                guard
                    colorPipelines.add(
                        active.planeColor, blobs: blobs(), plane: planeId, into: &builder)
                else { return false }
            } else if active.planeColor?.pipeline != nil {
                return false
            }
            if let overlayPlane {
                guard
                    overlayPlane.add(
                        active.overlay, crtc: crtcId, blobs: overlayBlobs, into: &builder)
                else { return false }
            } else if active.overlay != nil {
                return false
            }
            // In the commit of the plane it completes, and neutral in every
            // other: a CRTC keeps what an earlier program left.
            let curve = active.planeColor?.outputCurve
            if let properties = props.crtcOutputCurve {
                var table: UInt32 = 0
                if let curve {
                    guard let blob = blobs().blob(for: curve) else { return false }
                    table = blob
                }
                properties.add(curve, blob: table, crtc: crtcId, into: &builder)
            } else if curve != nil {
                return false
            }
            addCursorPlaneState(into: &builder, cursor: active.cursor)
            if let writeback {
                builder.add(
                    objectId: writeback.connectorId, propertyId: writeback.crtcIdProperty,
                    value: UInt64(crtcId), label: "writeback.CRTC_ID")
                if let request = active.writeback {
                    builder.add(
                        objectId: writeback.connectorId,
                        propertyId: writeback.framebufferProperty,
                        value: UInt64(request.framebufferID), label: "writeback.WRITEBACK_FB_ID")
                    if request.outFencePointer != 0 {
                        builder.add(
                            objectId: writeback.connectorId, propertyId: writeback.outFenceProperty,
                            value: request.outFencePointer,
                            label: "writeback.WRITEBACK_OUT_FENCE_PTR")
                    }
                }
            }
            OutputColorSignal.add(
                into: &builder,
                connectorId: connectorId,
                planeId: planeId,
                crtcId: crtcId,
                props: props,
                hdrMetadataBlob: hdrMetadataBlobId,
                includePlaneState: false)
            addOptionalAtomicProperty(
                into: &builder, objectId: crtcId,
                propertyId: props.crtcVrrEnabled,
                value: active.vrrEnabled ? 1 : 0,
                label: "crtc.VRR_ENABLED")
        }
        return true
    }

    private func blobs() -> DrmPlaneColorBlobs {
        if let planeColorBlobs { return planeColorBlobs }
        let made = DrmPlaneColorBlobs(fd: deviceFd)
        planeColorBlobs = made
        return made
    }

    private func overlayBlobs() -> DrmPlaneColorBlobs {
        if let overlayColorBlobs { return overlayColorBlobs }
        let made = DrmPlaneColorBlobs(fd: deviceFd)
        overlayColorBlobs = made
        return made
    }

    private func addOptionalAtomicProperty(
        into builder: inout AtomicRequestBuilder,
        objectId: UInt32,
        propertyId: UInt32,
        value: UInt64,
        label: String
    ) {
        guard propertyId != 0 else { return }
        builder.add(
            objectId: objectId,
            propertyId: propertyId,
            value: value,
            label: label)
    }

    /// The atomic-commit flags for a scanout: live event-producing flips are
    /// nonblocking, while a modeset is additionally allowed when requested or
    /// when toggling VRR. Teardown uses its own deliberately blocking commit.
    func commitFlags(requestedVrr: Bool, pageFlipEvent: Bool, modeset: Bool) -> UInt32 {
        var flags = vrr.flagsForCommit(requestedVrr: requestedVrr)
        if modeset { flags |= drmModeAtomicAllowModeset }
        if pageFlipEvent {
            flags |= UInt32(DRM_MODE_PAGE_FLIP_EVENT)
            flags |= drmModeAtomicNonblock
        }
        return flags
    }

    /// Whether this frame requests VRR, given whether one client's window
    /// fills the output.
    func requestedVrr(clientFillsOutput: Bool) -> Bool {
        vrr.requestedFor(clientFillsOutput: clientFillsOutput)
    }

    /// A composed primary always uses the binding's full extent and format.
    /// Only its color program can vary. Cursor ownership and position are
    /// checked independently at submission.
    struct FixedComposition: Equatable {
        let color: DrmPlaneColorSolution?
    }

    private var composition: FixedComposition?

    func forgetComposition() { composition = nil }

    /// A test borrows the acquire fence and never arms an output fence or
    /// a flip. Plane assignments, mode permissions and writeback destination
    /// are identical to those used by the following real request.
    struct Proposal {
        var state: DrmAtomicOutputState.Active
        let modeset: Bool
        let requiresTest: Bool
        var composed = false

        var fixedComposition: FixedComposition? {
            guard composed, !state.vrrEnabled, state.writeback == nil, state.overlay == nil else {
                return nil
            }
            return FixedComposition(color: state.planeColor)
        }

        func request(testing: Bool) -> DrmAtomicOutputState.Active {
            var active = state
            if testing { active.writeback?.outFencePointer = 0 }
            return active
        }
    }

    /// A timed flip changes only the primary buffer and its fence. Resending
    /// the whole pipeline also orders other channels behind that buffer.
    /// Leave transitions to the ordinary, cancellable software wait.
    func addTimedPrimary(_ proposal: Proposal, into builder: inout AtomicRequestBuilder) -> Bool {
        guard let composition, proposal.fixedComposition == composition,
            !proposal.modeset, active, supportsInFence, proposal.state.inFenceFD >= 0
        else { return false }
        addPrimaryBuffer(
            into: &builder, fbId: proposal.state.framebufferID, inFenceFd: proposal.state.inFenceFD)
        return true
    }

    /// Stage of the last atomic attempt. A VRR retry can replace it.
    private(set) var lastAttempt = "pipeline"

    func commitScanout(
        retaining buffer: AnyObject, fbId: UInt32, requestedVrr: Bool, modeset: Bool,
        observe: Bool, earliestPTimer: UInt64? = nil,
        composed: Bool = false,
        requiresTest: Bool = false, inFenceFd: Int32 = -1,
        cursor: DrmCursorCommit? = nil,
        writeback: DrmAtomicOutputState.WritebackRequest? = nil,
        planeColor: DrmPlaneColorSolution? = nil,
        overlay: DrmOverlayPlane.State? = nil
    ) -> Int32 {
        let proposal = Proposal(
            state: .init(
                framebufferID: fbId, inFenceFD: inFenceFd,
                vrrEnabled: requestedVrr, cursor: cursor?.state, writeback: writeback,
                planeColor: planeColor, overlay: overlay), modeset: modeset,
            requiresTest: requiresTest, composed: composed)
        return submit(proposal, retaining: buffer, cursor: cursor?.reservation) {
            state, flags, cookie in
            guard var builder = AtomicRequestBuilder() else { return -EINVAL }
            if earliestPTimer != nil {
                guard addTimedPrimary(proposal, into: &builder) else { return -EINVAL }
            } else if !addAtomicState(.active(state), into: &builder) {
                return -EINVAL
            }
            guard
                builder.addTiming(
                    crtc: crtcId, props: props, observe: observe, earliestPTimer: earliestPTimer)
            else { return -EINVAL }
            guard let cookie else {
                if builder.validates(fd: deviceFd, flags: flags) { return 0 }
                let code = rendererErrno()
                return -(code == 0 ? EINVAL : code)
            }
            return builder.commit(fd: deviceFd, flags: flags, cookie: cookie)
        }
    }

    /// Only an accepted real request transfers ownership. Retry one
    /// rejected VRR combination at fixed refresh, changing nothing else.
    func submit(
        _ proposed: Proposal, retaining buffer: AnyObject, cursor: AnyObject?,
        issue: (DrmAtomicOutputState.Active, UInt32, UInt64?) -> Int32
    ) -> Int32 {
        var proposal = proposed
        lastAttempt = "pipeline"
        guard lifecycleState.admitsScanoutCommit else { return -EBUSY }
        for attempt in 0...1 {
            let variable = proposal.state.vrrEnabled
            let flags = commitFlags(
                requestedVrr: variable, pageFlipEvent: false, modeset: proposal.modeset)
            var result: Int32 = 0
            if proposal.requiresTest || flags != 0 || attempt > 0 {
                lastAttempt = "test"
                result = issue(proposal.request(testing: true), flags, nil)
            }
            if result == 0 {
                lastAttempt = "commit"
                let cookie = commitIDs.issue()
                result = issue(
                    proposal.request(testing: false),
                    commitFlags(
                        requestedVrr: variable, pageFlipEvent: true, modeset: proposal.modeset),
                    cookie)
                if result == 0 {
                    composition = proposal.fixedComposition
                    noteScanoutCommitAccepted(
                        cookie: cookie, retaining: buffer, cursor: cursor, requestedVrr: variable)
                    if attempt > 0 { vrr.noteFixedFallback() }
                    return 0
                }
            }
            guard variable, result == -EINVAL || result == -ENOSPC || result == -ERANGE else {
                return result
            }
            rendererDrmLog.info(
                "connector \(connectorId): VRR proposal rejected rc=\(result), retrying fixed refresh"
            )
            proposal.state.vrrEnabled = false
        }
        return -EINVAL
    }

    func retainsCursor(_ cursor: DrmCursorCommit) -> Bool {
        frontCursor === cursor.reservation
    }

    /// A draining output still owns a flip but takes no more updates.
    var canMoveRetainedCursor: Bool {
        lifecycleState == .pageFlipPending && !pendingCursorOnly && frontCursor != nil
            && frontCursor === pendingCursor
    }

    /// The primary owns both reservations and the sole event cookie.
    func movePendingCursor(x: Int32, y: Int32) -> Bool {
        guard canMoveRetainedCursor, cursorPlaneId != 0, var builder = AtomicRequestBuilder(),
            builder.add(
                objectId: cursorPlaneId, propertyId: cursorProps.crtcX,
                value: UInt64(bitPattern: Int64(x)), label: "cursor.CRTC_X"),
            builder.add(
                objectId: cursorPlaneId, propertyId: cursorProps.crtcY,
                value: UInt64(bitPattern: Int64(y)), label: "cursor.CRTC_Y")
        else { return false }
        return builder.commit(fd: deviceFd, flags: drmModeAtomicNonblock) == 0
    }

    /// Unlike a position store, this commit owns a page-flip event.
    func commitCursor(_ cursor: DrmCursorCommit) -> Int32 {
        guard lifecycleState == .active, cursorPlaneId != 0 else { return -EBUSY }
        guard var builder = AtomicRequestBuilder() else { return -EINVAL }
        addCursorPlaneState(into: &builder, cursor: cursor.state)
        let flags = UInt32(DRM_MODE_PAGE_FLIP_EVENT) | drmModeAtomicNonblock
        let cookie = commitIDs.issue()
        let rc = builder.commit(fd: deviceFd, flags: flags, cookie: cookie)
        if rc == 0 { noteCursorCommitAccepted(cookie: cookie, retaining: cursor.reservation) }
        return rc
    }

    func noteCursorCommitAccepted(cookie: UInt64, retaining cursor: AnyObject?) {
        precondition(lifecycleState == .active)
        pendingCookie = cookie
        lifecycleState = .pageFlipPending
        pendingCursor = cursor
        pendingCursorOnly = true
    }

    /// Record the kernel borrow created by a successful page-flip commit. Kept
    /// separate from the syscall so the lifecycle and owner retention can be
    /// exercised without DRM hardware.
    func noteScanoutCommitAccepted(
        cookie: UInt64,
        retaining buffer: AnyObject,
        cursor: AnyObject? = nil,
        requestedVrr: Bool = false
    ) {
        precondition(lifecycleState.admitsScanoutCommit)
        pendingCookie = cookie
        lifecycleState = .pageFlipPending
        pendingScanout = buffer
        pendingCursor = cursor
        pendingCursorOnly = false
        vrr.applyAfterCommit(requestedVrr: requestedVrr)
        recovery.resetBusy()
    }

    /// A synchronous modeset has already replaced the previous front.
    /// No page flip event or client submission belongs to the blank image.
    func noteBlockingModeset(retaining buffer: AnyObject) {
        precondition(lifecycleState == .disabled)
        lifecycleState = .active
        frontScanout = buffer
    }

    /// Apply a drained page-flip completion and rotate the retained scanout buffers.
    /// The just-flipped `pendingScanout` is
    /// now the latched/displayed front; the previous front is no longer scanned
    /// out and is released here, returning it to the render pool.
    @discardableResult
    func notePageFlipComplete(cookie: UInt64, crtc: UInt32) -> Bool {
        guard cookie != 0, cookie == pendingCookie, crtc == 0 || crtc == crtcId else {
            return false
        }
        switch lifecycleState {
        case .pageFlipPending:
            lifecycleState = .active
        case .drainingPageFlip:
            lifecycleState = .drainingReady
        case .disabled, .active, .drainingReady:
            return false
        }
        pendingCookie = nil
        frontCursor = pendingCursor
        pendingCursor = nil
        if pendingCursorOnly {
            pendingCursorOnly = false
        } else {
            frontScanout = pendingScanout
            pendingScanout = nil
        }
        return true
    }

    /// Close the presentation gate and report whether a blocking disable can be
    /// attempted now. Repeated calls are idempotent and never release owners.
    @discardableResult
    func beginRetirement() -> Bool {
        switch lifecycleState {
        case .disabled, .drainingReady:
            return true
        case .active:
            lifecycleState = .drainingReady
            return true
        case .pageFlipPending:
            lifecycleState = .drainingPageFlip
            return false
        case .drainingPageFlip:
            return false
        }
    }

    /// Record the successful blocking disable before framebuffer owners are
    /// released.
    func noteScanoutDisabled() {
        precondition(
            lifecycleState == .disabled
                || lifecycleState == .drainingReady)
        lifecycleState = .disabled
        forgetComposition()
        frontScanout = nil
        pendingScanout = nil
        frontCursor = nil
        pendingCursor = nil
    }

    func enterDegradedRecovery(nowNs: UInt64) {
        recovery.enterDegraded(nowNs: nowNs)
    }

    /// Whether the degraded output is due for a recovery attempt and idle.
    func shouldAttemptRecovery(nowNs: UInt64) -> Bool {
        recovery.isRecoveryDue(nowNs: nowNs) && !pageFlipPending
    }

    func clearRecovery() {
        recovery.clear()
    }
}

/// Run one retryable, device-wide retirement transaction. The commit closure is
/// invoked only after every output has crossed its presentation barrier. `EBUSY`
/// keeps the outputs in `drainingReady` with all owners retained so the exact
/// disable can be tried again.
func retireDrmOutputs(
    _ outputs: [DrmOutput],
    commit: (_ outputsRequiringDisable: [DrmOutput]) -> DrmRetirementCommitResult
) -> RendererRetirementResult {
    guard !outputs.isEmpty else { return .complete }
    var ready = true
    for output in outputs {
        if !output.beginRetirement() { ready = false }
    }
    guard ready else { return .draining }

    // Disabled outputs and outputs whose device is already gone have no live
    // kernel CRTC ownership to clear. Excluding the latter is essential: issuing
    // an atomic commit on a lost device would convert a safely released lifetime
    // into a spurious retirement failure.
    let requiringDisable = outputs.filter {
        $0.lifecycleState == .drainingReady
    }
    guard !requiringDisable.isEmpty else { return .complete }

    switch commit(requiringDisable) {
    case .accepted:
        for output in requiringDisable { output.noteScanoutDisabled() }
        return .complete
    case .rejected(let code) where code == EBUSY:
        return .draining
    case .rejected:
        return .failed
    }
}
