import CompositorServer
import CompositorServerTypes
import BitmeadowGraphics
import BitmeadowWindowing
import WaylandServer
import WaylandServerDispatch

/// A rectangle in fractional buffer coordinates (wp_viewport source is fixed-point).
typealias WlFRect = BufferPixelRect

/// An integer size (wp_viewport destination override, in surface-local pixels).
struct WlSize: Equatable, Sendable {
    var width: Int32
    var height: Int32
}

extension WlSize {
    var surfaceLogicalSize: SurfaceLogicalSize {
        SurfaceLogicalSize(width: Double(width), height: Double(height))
    }
}

/// Surface-adjacent protocol state resolved as part of one content transaction.
struct SurfaceAuxState: Equatable, Sendable {
    var viewportSource: WlFRect?
    var viewportDestination: WlSize?
    var alphaMultiplier: UInt32 = .max
    /// The colors the client declared for the surface's content; nil
    /// when it declared none, which reads as sRGB.
    var color: SurfaceColor?
    var representation = SurfaceRepresentation()
    var syncAcquire: ClientSyncPoint?
    var syncRelease: ClientSyncPoint?

    /// Everything the client declared about its content's colors; nil when
    /// they are the working space's.
    var declaredColor: SurfaceColor? {
        guard representation.alpha != .premultiplied else { return color }
        var declared = color ?? .sRGB
        declared.alpha = representation.alpha
        return declared
    }
}

/// How a client declared its buffers' values stand for colors, as every
/// buffer reads until it does.
struct SurfaceRepresentation: Equatable, Sendable {
    /// Of a Y'CbCr buffer.
    var encoding = YCbCrEncoding.undeclared
    var alpha = SurfaceAlpha.premultiplied
}

/// The part of a surface that blurs what lies behind it.
enum SurfaceBlur {
    case everywhere
    case within(RegionSnapshot)
}

enum SurfaceAuxKind: Hashable {
    case viewport
    case fractionalScale
    case alphaModifier
    case colorManagement
    case colorRepresentation
    case kdeBlur
    case backgroundEffect
    case syncobj
    case fifo
    case commitTimer
}

@MainActor
protocol WlSurfaceCommitObserver: AnyObject {
    func captureSurfaceCommit(
        _ surface: WlSurface,
        bufferAttached: Bool,
        attachedBufferIsNonNull: Bool,
        attachedBufferSupportsExplicitSync: Bool,
        aux: inout SurfaceAuxState,
        effects: inout [() -> Void]
    ) -> Bool
}

@MainActor
protocol PreferredScaleSink: AnyObject {
    func sendPreferredScale(_ scale120: UInt32)
}

@MainActor
struct SurfaceCommit {
    let surfaceID: WlSurfaceID
    let commitID: UInt64
    let bufferAttached: Bool
    let bufferGeneration: UInt64
    let buffer: WaylandResourceReference<WlBufferServer>?
    let bufferPixelSize: BufferPixelSize
    let logicalContentSize: SurfaceLogicalSize
    let bufferScale: Int32
    let bufferTransform: BufferTransform
    let surfaceDamage: [WlRect]
    let bufferDamage: [WlRect]
    let opaqueRegion: RegionSnapshot?
    let inputRegion: RegionSnapshot?
    let isInitialCommit: Bool
    let aux: SurfaceAuxState
    let changesContent: Bool
    /// Whether the surface's image differs from the one it last applied only
    /// where the commit's damage says so: the image keeps its size, colors and
    /// place on the surface, and no commit's damage was lost in between.
    let damageIsComplete: Bool
}

@MainActor
protocol SurfaceSceneDelegate: AnyObject {
    func surfaceCommitted(_ commit: SurfaceCommit)
    func surfaceDestroyed(surfaceID: WlSurfaceID, clientSurfaceID: UInt32)
    /// The outputs that show `surface` changed.
    func surfaceOutputsChanged(_ surface: WlSurface)
    /// The subsurfaces and popups over `surface` have a new place in its
    /// window, and so has `surface` if it is a popup.
    func surfaceChildrenMoved(_ surface: WlSurface)
}

/// The sole accumulator for double-buffered core-surface state. Sticky values
/// remain after capture; per-commit resources move into exactly one immutable
/// `SurfaceTransaction`.
struct SurfacePendingState {
    var bufferAttached = false
    var buffer: WaylandResourceReference<WlBufferServer>?
    var releaseCallbacks: [WaylandResourceReference<WlCallbackServer>] = []
    var offsetX: Int32 = 0
    var offsetY: Int32 = 0
    var surfaceDamage: [WlRect] = []
    var bufferDamage: [WlRect] = []
    var frameCallbacks: [WaylandResourceReference<WlCallbackServer>] = []
    var presentationFeedbacks: [WaylandResourceReference<WpPresentationFeedbackServer>] = []
    var bufferScale: Int32 = 1
    var bufferTransform = BufferTransform.none
    var opaque: SurfacePendingField<RegionSnapshot> = .unchanged
    var input: SurfacePendingField<RegionSnapshot> = .unchanged
    var viewportSource: WlFRect?
    var viewportSourceSet = false
    var viewportDestination: WlSize?
    var viewportDestinationSet = false
    var alphaMultiplier: UInt32 = .max
    var alphaMultiplierSet = false
    var color: SurfaceColor?
    var colorSet = false
    var representation = SurfaceRepresentation()
    var representationSet = false
    var constraints = ContentUpdateConstraints()

    mutating func capture(
        bufferUse: SurfaceBufferUse?,
        commitID: UInt64,
        isInitial: Bool,
        syncAcquire: ClientSyncPoint?,
        syncRelease: ClientSyncPoint?,
        readiness: BufferReadiness?,
        effects: [() -> Void],
        roleState: SurfaceRoleState,
        topology: SubsurfaceTopologyUpdate,
        descendants: [SurfaceDescendantUpdate]
    ) -> SurfaceTransaction {
        let transaction = SurfaceTransaction(
            commitID: commitID,
            bufferAttached: bufferAttached,
            buffer: buffer,
            bufferUse: bufferUse,
            offsetX: offsetX,
            offsetY: offsetY,
            bufferScale: bufferScale,
            bufferTransform: bufferTransform,
            opaque: opaque,
            input: input,
            surfaceDamage: surfaceDamage,
            bufferDamage: bufferDamage,
            frameCallbacks: frameCallbacks,
            presentationFeedbacks: presentationFeedbacks,
            isInitial: isInitial,
            auxViewportSource: viewportSource,
            auxViewportSourceSet: viewportSourceSet,
            auxViewportDestination: viewportDestination,
            auxViewportDestinationSet: viewportDestinationSet,
            auxAlphaMultiplier: alphaMultiplier,
            auxAlphaMultiplierSet: alphaMultiplierSet,
            auxColor: color,
            auxColorSet: colorSet,
            auxRepresentation: representation,
            auxRepresentationSet: representationSet,
            syncAcquire: syncAcquire,
            syncRelease: syncRelease,
            readiness: readiness,
            effects: effects,
            roleState: roleState,
            topology: topology,
            descendants: descendants,
            constraints: constraints)

        bufferAttached = false
        buffer = nil
        releaseCallbacks = []
        offsetX = 0
        offsetY = 0
        opaque = .unchanged
        input = .unchanged
        surfaceDamage.removeAll(keepingCapacity: true)
        bufferDamage.removeAll(keepingCapacity: true)
        frameCallbacks.removeAll(keepingCapacity: true)
        presentationFeedbacks.removeAll(keepingCapacity: true)
        viewportSourceSet = false
        viewportDestinationSet = false
        alphaMultiplierSet = false
        colorSet = false
        representationSet = false
        constraints = ContentUpdateConstraints()
        return transaction
    }
}
