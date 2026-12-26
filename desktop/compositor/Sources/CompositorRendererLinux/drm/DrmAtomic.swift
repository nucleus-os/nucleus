// Swift atomic-commit builder + atomic property groups over real
// libdrm.
//
// `AtomicRequestBuilder` owns the opaque libdrm `drmModeAtomicReq` (alloc on
// init, free on `deinit`) and, alongside populating it through
// `drmModeAtomicAddProperty`, records a typed labelled entry per property. The
// typed shadow is what makes validation and the failed-request diagnostic dump
// possible — the opaque request the kernel sees is unreadable, so the builder
// keeps the (object, property, value, label) triples so a
// rejected commit names which property failed.
//
// `AtomicProps` / `PlaneAtomicProps` are the cached property-ID groups one
// output pipeline commits through. Discovery
// resolves each ID by name through `DrmProperties`; the pure
// `discover(connector:crtc:plane:)` overload and `hasRequired` gates are exercised
// without DRM hardware.

import Glibc
import CompositorDrmC

// MARK: - Atomic request builder

/// Builds one atomic commit: populates the opaque libdrm `drmModeAtomicReq`
/// while recording a typed labelled shadow of every property for validation and
/// the failed-request diagnostic dump. Noncopyable — one owner, freed once.
@safe struct AtomicRequestBuilder: ~Copyable {
    /// One recorded property assignment. The label (e.g. "plane.FB_ID") names
    /// the property in a rejection dump where only opaque IDs are otherwise
    /// visible.
    struct Entry: Sendable, Equatable {
        var objectId: UInt32
        var propertyId: UInt32
        var value: UInt64
        var label: String
    }

    private let req: drmModeAtomicReqPtr
    private(set) var entries: [Entry] = []
    private var failed = false

    init?() {
        guard let r = unsafe drmModeAtomicAlloc() else { return nil }
        unsafe self.req = r
    }

    var count: Int { entries.count }

    /// Record and stage one property. Returns false if libdrm rejected the add
    /// (it grows the request on the C side); the typed entry is recorded
    /// regardless so a failed build still dumps what was attempted.
    @discardableResult
    mutating func add(objectId: UInt32, propertyId: UInt32, value: UInt64, label: String) -> Bool {
        let rc = unsafe drmModeAtomicAddProperty(
            req, objectId, propertyId, value)
        if rc < 0 { failed = true }
        entries.append(
            Entry(objectId: objectId, propertyId: propertyId, value: value, label: label))
        return rc >= 0
    }

    /// Submit the staged request. Returns libdrm's result (0 on success, a
    /// negative errno otherwise). `flags` carries `DRM_MODE_ATOMIC_*` /
    /// `DRM_MODE_PAGE_FLIP_*`. Only event requests carry a nonzero cookie.
    borrowing func commit(fd: Int32, flags: UInt32, cookie: UInt64 = 0)
        -> Int32
    {
        guard !failed else { return -EINVAL }
        precondition((flags & UInt32(DRM_MODE_PAGE_FLIP_EVENT) != 0) == (cookie != 0))
        let result = unsafe nucleus_drm_commit(fd, req, flags, cookie)
        // Normalize the ioctl form as well as negative errno returns.
        return result == -1 ? -max(1, rendererErrno()) : result
    }

    /// Validate the staged request as a kernel test-only commit (no scanout
    /// change). True when the kernel would accept it.
    borrowing func validates(fd: Int32, flags: UInt32 = 0) -> Bool {
        guard !failed else { return false }
        return unsafe drmModeAtomicCommit(
            fd,
            req,
            flags | UInt32(DRM_MODE_ATOMIC_TEST_ONLY),
            nil) == 0
    }

    /// Test and real commits carry the same absolute hardware constraint.
    /// Zero would clear the gate. A failed addition must abort the request.
    mutating func addTiming(
        crtc: UInt32, props: AtomicProps, observe: Bool, earliestPTimer: UInt64?
    ) -> Bool {
        if let earliestPTimer {
            guard earliestPTimer != 0, props.crtcEarliestPTimer != 0,
                add(
                    objectId: crtc, propertyId: props.crtcEarliestPTimer, value: earliestPTimer,
                    label: "crtc.NV_NUCLEUS_EARLIEST_PTIMER")
            else { return false }
        }
        guard observe else { return true }
        return props.crtcObserve != 0
            && add(
                objectId: crtc, propertyId: props.crtcObserve, value: 1,
                label: "crtc.NV_NUCLEUS_OBSERVE")
    }

    /// The labelled property dump for a rejected commit — the recorded
    /// (object, property, value) triples with the property label prepended.
    borrowing func diagnosticLines() -> [String] {
        entries.enumerated().map { index, entry in
            "atomic[\(index)]: \(entry.label) obj=\(entry.objectId) prop=\(entry.propertyId) value=0x\(String(entry.value, radix: 16))"
        }
    }

    deinit { unsafe drmModeAtomicFree(req) }
}

// MARK: - Atomic property groups

/// The plane property IDs an atomic commit assigns. 0 means the property is
/// absent on this plane.
struct PlaneAtomicProps: Sendable, Equatable {
    var fbId: UInt32 = 0
    var crtcId: UInt32 = 0
    var srcX: UInt32 = 0
    var srcY: UInt32 = 0
    var srcW: UInt32 = 0
    var srcH: UInt32 = 0
    var crtcX: UInt32 = 0
    var crtcY: UInt32 = 0
    var crtcW: UInt32 = 0
    var crtcH: UInt32 = 0
    var inFenceFd: UInt32 = 0
    var colorRange: UInt32 = 0

    init(
        fbId: UInt32 = 0, crtcId: UInt32 = 0, srcX: UInt32 = 0, srcY: UInt32 = 0,
        srcW: UInt32 = 0, srcH: UInt32 = 0, crtcX: UInt32 = 0, crtcY: UInt32 = 0,
        crtcW: UInt32 = 0, crtcH: UInt32 = 0, inFenceFd: UInt32 = 0, colorRange: UInt32 = 0
    ) {
        self.fbId = fbId
        self.crtcId = crtcId
        self.srcX = srcX
        self.srcY = srcY
        self.srcW = srcW
        self.srcH = srcH
        self.crtcX = crtcX
        self.crtcY = crtcY
        self.crtcW = crtcW
        self.crtcH = crtcH
        self.inFenceFd = inFenceFd
        self.colorRange = colorRange
    }

    /// The properties `plane` has.
    init(_ plane: [DrmPropertyEntry]) {
        func id(_ name: String) -> UInt32 { DrmProperties.findId(in: plane, name: name) }
        self.init(
            fbId: id("FB_ID"), crtcId: id("CRTC_ID"), srcX: id("SRC_X"), srcY: id("SRC_Y"),
            srcW: id("SRC_W"), srcH: id("SRC_H"), crtcX: id("CRTC_X"), crtcY: id("CRTC_Y"),
            crtcW: id("CRTC_W"), crtcH: id("CRTC_H"), inFenceFd: id("IN_FENCE_FD"),
            colorRange: id("COLOR_RANGE"))
    }

    /// The geometry + framebuffer props a scanout commit cannot omit. IN_FENCE_FD
    /// and COLOR_RANGE are optional.
    var hasRequired: Bool {
        fbId != 0 && crtcId != 0 && srcX != 0 && srcY != 0 && srcW != 0 && srcH != 0 && crtcX != 0
            && crtcY != 0 && crtcW != 0 && crtcH != 0
    }
}

/// The cached DRM atomic property metadata for one output pipeline (connector +
/// CRTC + primary plane). Property ids use 0 for absence. `crtcGammaLutSize`
/// is the immutable value of `GAMMA_LUT_SIZE`, not a property id.
struct AtomicProps: Sendable, Equatable {
    var connCrtcId: UInt32 = 0
    var connBroadcastRgb: UInt32 = 0
    var connMaxBpc: UInt32 = 0
    /// The bits per component the scanout buffer is written for: the top of
    /// `max bpc`'s range, which the compositor sets, or
    /// `driverChosenLinkBits` on a connector without the property.
    var linkBitsPerComponent: Int = 8

    /// A connector without `max bpc`, as on NVIDIA's driver, leaves the
    /// link's depth to its driver, which reduces a deeper buffer with its
    /// own dithering: ten bits lose nothing on a narrower link and keep
    /// every bit on one that carries them.
    static let driverChosenLinkBits = 10
    /// The connector's `Colorspace` and its `Default` and `BT2020_RGB`
    /// values; 0 when it has none.
    var connColorspace: UInt32 = 0
    var colorspaceDefault: UInt64 = 0
    var colorspaceBT2020: UInt64? = nil
    var connHdrOutputMetadata: UInt32 = 0
    var crtcActive: UInt32 = 0
    var crtcModeId: UInt32 = 0
    var crtcVrrEnabled: UInt32 = 0
    var crtcObserve: UInt32 = 0
    var crtcEarliestPTimer: UInt32 = 0
    var crtcOutFencePtr: UInt32 = 0
    var crtcGammaLut: UInt32 = 0
    var crtcGammaLutSize: UInt32 = 0
    var crtcDegammaLut: UInt32 = 0
    var crtcCtm: UInt32 = 0
    /// NVIDIA's transfer function for the CRTC; nil on any other driver.
    var crtcOutputCurve: NvidiaOutputCurveProperties? = nil
    var planeFbId: UInt32 = 0
    var planeCrtcId: UInt32 = 0
    var planeSrcX: UInt32 = 0
    var planeSrcY: UInt32 = 0
    var planeSrcW: UInt32 = 0
    var planeSrcH: UInt32 = 0
    var planeCrtcX: UInt32 = 0
    var planeCrtcY: UInt32 = 0
    var planeCrtcW: UInt32 = 0
    var planeCrtcH: UInt32 = 0
    var planeInFenceFd: UInt32 = 0
    var planeColorRange: UInt32 = 0
    /// What the plane decodes YCbCr by; nil where it has no such properties.
    var planeDecoding: DrmDecodingProperties? = nil

    /// The primary-plane subset, mirroring `primaryPlaneProps`.
    var primaryPlaneProps: PlaneAtomicProps {
        PlaneAtomicProps(
            fbId: planeFbId, crtcId: planeCrtcId,
            srcX: planeSrcX, srcY: planeSrcY, srcW: planeSrcW, srcH: planeSrcH,
            crtcX: planeCrtcX, crtcY: planeCrtcY, crtcW: planeCrtcW, crtcH: planeCrtcH,
            inFenceFd: planeInFenceFd, colorRange: planeColorRange)
    }

    /// The minimum property set a modeset+scanout commit needs.
    var hasRequired: Bool {
        connCrtcId != 0 && crtcActive != 0 && crtcModeId != 0 && primaryPlaneProps.hasRequired
    }
}

enum AtomicPropsDiscovery {
    /// Resolve the pipeline's atomic property IDs from already-enumerated
    /// per-object property entries. Pure — the testable seam mirroring
    /// `discoverAtomicProps`, keyed on the exact KMS property names.
    static func discover(
        connector: [DrmPropertyEntry],
        crtc: [DrmPropertyEntry],
        plane: [DrmPropertyEntry]
    ) -> AtomicProps {
        func findConn(_ name: String) -> UInt32 { DrmProperties.findId(in: connector, name: name) }
        func findCrtc(_ name: String) -> UInt32 { DrmProperties.findId(in: crtc, name: name) }
        func findCrtcValue(_ name: String) -> UInt32 {
            guard let value = DrmProperties.findValue(in: crtc, name: name),
                let narrowed = UInt32(exactly: value)
            else { return 0 }
            return narrowed
        }
        func findPlane(_ name: String) -> UInt32 { DrmProperties.findId(in: plane, name: name) }
        let maxBpc = connector.first { $0.name == "max bpc" }
        let colorspace = connector.first { $0.name == "Colorspace" }
        return AtomicProps(
            connCrtcId: findConn("CRTC_ID"),
            connBroadcastRgb: findConn("Broadcast RGB"),
            connMaxBpc: maxBpc?.id ?? 0,
            linkBitsPerComponent: maxBpc?.range.map { Int(clamping: $0.upperBound) }
                ?? AtomicProps.driverChosenLinkBits,
            connColorspace: colorspace?.id ?? 0,
            colorspaceDefault: colorspace?.enumValue(named: "Default") ?? 0,
            colorspaceBT2020: colorspace?.enumValue(named: "BT2020_RGB"),
            connHdrOutputMetadata: findConn("HDR_OUTPUT_METADATA"),
            crtcActive: findCrtc("ACTIVE"),
            crtcModeId: findCrtc("MODE_ID"),
            crtcVrrEnabled: findCrtc("VRR_ENABLED"),
            crtcObserve: crtc.contains {
                $0.name == "NV_NUCLEUS_IMAGE_ABI" && $0.immutable && $0.value == 1
            } ? findCrtc("NV_NUCLEUS_OBSERVE") : 0,
            crtcEarliestPTimer: findCrtc("NV_NUCLEUS_EARLIEST_PTIMER"),
            crtcOutFencePtr: findCrtc("OUT_FENCE_PTR"),
            crtcGammaLut: findCrtc("GAMMA_LUT"),
            crtcGammaLutSize: findCrtcValue("GAMMA_LUT_SIZE"),
            crtcDegammaLut: findCrtc("DEGAMMA_LUT"),
            crtcCtm: findCrtc("CTM"),
            crtcOutputCurve: NvidiaOutputCurveProperties.discover(crtc: crtc),
            planeFbId: findPlane("FB_ID"),
            planeCrtcId: findPlane("CRTC_ID"),
            planeSrcX: findPlane("SRC_X"),
            planeSrcY: findPlane("SRC_Y"),
            planeSrcW: findPlane("SRC_W"),
            planeSrcH: findPlane("SRC_H"),
            planeCrtcX: findPlane("CRTC_X"),
            planeCrtcY: findPlane("CRTC_Y"),
            planeCrtcW: findPlane("CRTC_W"),
            planeCrtcH: findPlane("CRTC_H"),
            planeInFenceFd: findPlane("IN_FENCE_FD"),
            planeColorRange: findPlane("COLOR_RANGE"),
            planeDecoding: DrmDecodingProperties(plane: plane))
    }

    /// Resolve the pipeline's atomic property IDs live, enumerating each object's
    /// properties once through libdrm. Mirrors `discoverAtomicProps`.
    static func discover(
        fd: Int32,
        connectorId: UInt32,
        crtcId: UInt32,
        planeId: UInt32
    ) -> AtomicProps {
        discover(
            connector: DrmProperties.enumerate(fd: fd, objectId: connectorId, kind: .connector),
            crtc: DrmProperties.enumerate(fd: fd, objectId: crtcId, kind: .crtc),
            plane: DrmProperties.enumerate(fd: fd, objectId: planeId, kind: .plane))
    }
}
