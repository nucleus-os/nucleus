package enum ImageRegistrationError: Error, Sendable, Equatable {
    case invalidHandle
    case invalidArgument
    case outOfMemory
    case backendFailure
}

package enum PaintContentRegistrationError: Error, Sendable, Equatable {
    case invalidHandle
    case invalidArgument
    case outOfMemory
}

package enum RuntimeEffectRegistrationError: Error, Sendable, Equatable {
    case invalidHandle
    case invalidArgument
    case outOfMemory
}

/// Why a client surface could not be bound as layer content.
package enum ClientSurfaceBindError: Error, Sendable, Equatable {
    /// The id is zero, which names no surface.
    case invalidArgument
}

/// Registers image sources with a host runtime, which decodes them when they
/// are first drawn. Each call returns a handle holding one reference, which
/// the caller releases through the host's image lifecycle.
///
/// A file is named by its path and bounds: registering the same name again
/// returns the same handle with another reference. Bytes in memory have no
/// name, so each registration of them is a new handle, and a caller that
/// wants one image in two places shares the handle.
///
/// The registration keeps the bytes it is given until its last reference is
/// released. They are taken as arrays for that reason: the host retains the
/// caller's storage instead of copying it, and a caller that keeps its array
/// holds the same bytes, not a second copy.
@MainActor
package protocol ImageRegistrar: AnyObject {
    /// Register the file at `path`, to decode within `maxWidth` by
    /// `maxHeight` pixels.
    func register(path: String, maxWidth: UInt32, maxHeight: UInt32) throws(ImageRegistrationError)
        -> UInt64

    /// Register encoded bytes already in memory — a `data:` URI, or any blob
    /// with no path to point at — to decode within `maxWidth` by `maxHeight`
    /// pixels.
    func register(
        encoded: [UInt8], maxWidth: UInt32, maxHeight: UInt32
    ) throws(ImageRegistrationError) -> UInt64

    /// Register decoded pixels, as notifications deliver them over D-Bus.
    ///
    /// `rowStride` is separate from `width` because senders pad rows, and
    /// `order` because they disagree about byte order. Both are the sender's
    /// to state, not ours to assume. Pixels that do not hold the geometry
    /// stated for them are refused as an invalid argument.
    func register(
        pixels: [UInt8], width: UInt32, height: UInt32, rowStride: UInt32,
        order: PixelChannelOrder, isPremultiplied: Bool
    ) throws(ImageRegistrationError) -> UInt64
}

/// Where a layer places a drawing of one text line, which keeps its own size
/// while the layer resizes around it.
///
/// The drawing's origin lies `unit` of the layer's width from the layer's
/// left edge, moved by `offset` points. A line that starts at the left edge
/// has neither. A centered line has a unit of one half and an offset of
/// minus half its advance.
package struct PaintAnchor: Swift.Sendable, Swift.Equatable {
    package var unit: Swift.Float
    package var offset: Swift.Float

    package init(unit: Swift.Float = 0, offset: Swift.Float = 0) {
        self.unit = unit
        self.offset = offset
    }

    /// The points from the left edge of a layer `width` points wide to the
    /// drawing's origin. Text aligns within the whole points of a width.
    package func origin(in width: Swift.Double) -> Swift.Double {
        Swift.Double(unit) * width.rounded(.down) + Swift.Double(offset)
    }

    /// The same distance in whole output pixels at `scale` pixels a point.
    /// Every width shows the same pixels of the drawing, so it only ever
    /// moves by whole pixels. A text command that snaps, drawn at
    /// `origin(in:)`, starts on the same pixel.
    package func pixelOrigin(in width: Swift.Float, scale: Swift.Float) -> Swift.Float {
        (Swift.Float(origin(in: Swift.Double(width))) * scale).rounded()
    }
}

/// Registers a recorded drawing with a resource host and returns the handle
/// layer content names it by.
///
/// A registration takes the arrays it is given: the host retains `commands`
/// and `payload` without copying them.
@MainActor
package protocol PaintContentRegistrar: AnyObject {
    /// Register a drawing `width` by `height` points in size.
    ///
    /// `payload` carries the variable-length data commands reference through
    /// `payloadOffset`/`payloadLength` — path verbs and points, gradient stops,
    /// effect uniforms. It is opaque here; only the rasterizer interprets it.
    /// A command whose flags are unknown, or whose payload range lies outside
    /// `payload`, is refused as an invalid argument.
    ///
    /// `resources` own what the commands name by handle, such as text layouts.
    /// The drawing keeps them for as long as anything may draw it.
    ///
    /// With an `anchor` the drawing is a single text command `width` by
    /// `height` points of ink, which each layer places and cuts to its own
    /// bounds. Without one the drawing fills the layer.
    func register(
        resourceHostHandle: UInt64,
        width: Float,
        height: Float,
        commands: [BitmeadowGraphics.PaintCommand],
        payload: [UInt8],
        anchor: PaintAnchor?,
        resources: [any AnyObject & Sendable]
    ) throws(PaintContentRegistrationError) -> UInt64
}

/// Registers an SkSL program source and returns a handle. Compilation happens
/// in the renderer at rasterization time, so registration is GPU-independent.
@MainActor
package protocol RuntimeEffectRegistrar: AnyObject {
    func register(sksl: String) throws(RuntimeEffectRegistrationError) -> UInt64
}

/// Binds client surfaces, content a client or the compositor owns outside
/// the layer tree, for layers to show.
@MainActor
package protocol ClientSurfaceBinder: AnyObject {
    /// The handle layer content names the surface `clientSurfaceID` by.
    func bind(clientSurfaceID: UInt64) throws(ClientSurfaceBindError) -> UInt64
}

package protocol PaintContentLifecycle: AnyObject, Sendable {
    func retain(resourceHostHandle: UInt64, handle: UInt64)
    func release(resourceHostHandle: UInt64, handle: UInt64)
}

package protocol ImageLifecycle: AnyObject, Sendable {
    func retain(resourceHostHandle: UInt64, handle: UInt64)
    func release(resourceHostHandle: UInt64, handle: UInt64)
}

/// Refcount hooks for a registered SkSL program. Handle-only, like
/// `ClientSurfaceLifecycle`: the effect store is process-global, so there is no
/// per-resource-host scoping to carry.
package protocol RuntimeEffectLifecycle: AnyObject, Sendable {
    func retain(handle: UInt64)
    func release(handle: UInt64)
}

package protocol SnapshotLifecycle: AnyObject, Sendable {
    func retain(resourceHostHandle: UInt64, handle: UInt64)
    func release(resourceHostHandle: UInt64, handle: UInt64)
}

/// Keeps a bound client surface for as long as layer content names it.
package protocol ClientSurfaceLifecycle: AnyObject, Sendable {
    /// Keep the surface `handle` names for one more holder.
    func retain(handle: UInt64)
    /// Give up one holder's claim on the surface `handle` names.
    func release(handle: UInt64)
}
