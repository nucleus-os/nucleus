public import BitmeadowGraphics
package import Layers
public import BitmeadowGeometry

/// One registered image file, owning its registration for as long as it lives.
///
/// This is the producer the view tier lacked. Registration hands back a handle at
/// refcount one, so *something* must own that reference and drop it — an object
/// whose lifetime is the registration's is the cheapest way to make that
/// impossible to get wrong, and it lets a view release simply by forgetting.
///
/// Registration is by path and decode bounds; the renderer decodes lazily at
/// rasterization. Nothing here touches the GPU, so it works in a headless
/// bring-up where no recorder exists.
@MainActor
public final class ImageResource {
    public let handle: ImageHandle
    public let path: String

    /// The bounds the file was registered to decode within. Part of the
    /// registration's identity, not a hint: the store dedupes on path *and*
    /// bounds, so a different size is a different handle and a different decode.
    public let decodeSize: Size

    /// The image's own size in pixels, as its encoding states it: what the
    /// request pipeline read from the header, or the size of registered
    /// pixels. `nil` for a vector document, which takes the size it is drawn
    /// at, and for an encoded registration made outside the pipeline.
    public package(set) var pixelSize: Size?

    private let resourceHostHandle: UInt64
    private let resourceLifetime: LayerResourceLifetime

    /// Adopt a registration already created by the request/cache owner.
    package init(
        registeredHandle: UInt64,
        source: String,
        decodeSize: Size,
        resourceHostHandle: UInt64,
        runtimeHost: LayerRuntimeHost
    ) {
        precondition(
            registeredHandle != 0 && resourceHostHandle != 0,
            "an adopted image registration must be owned")
        self.handle = ImageHandle(id: registeredHandle)
        self.path = DataURI.parse(source) == nil ? source : ""
        self.decodeSize = decodeSize
        self.resourceHostHandle = resourceHostHandle
        self.resourceLifetime = runtimeHost.resourceLifetime
    }

    /// Register `path`, or fail.
    ///
    /// Returns `nil` rather than throwing on a missing host, because "no host
    /// installed" is the headless-test and pre-bring-up case rather than a
    /// caller error, and a view that cannot show an image should draw nothing
    /// rather than take the process down.
    ///
    /// - Parameter decodeSize: the positive target-pixel box to decode within.
    ///   Callers that need intrinsic dimensions probe metadata before creating
    ///   the rasterization request.
    package init?(
        path: String, decodeSize: Size,
        resourceHostHandle: UInt64,
        runtimeHost: LayerRuntimeHost
    ) {
        guard !path.isEmpty, resourceHostHandle != 0 else { return nil }
        let registrar = runtimeHost.operations.imageRegistrar
        let maxWidth = ImageResource.pixelBound(decodeSize.width)
        let maxHeight = ImageResource.pixelBound(decodeSize.height)
        guard maxWidth > 0, maxHeight > 0 else { return nil }

        let raw: UInt64
        do {
            raw = try registrar.register(
                path: path,
                maxWidth: maxWidth,
                maxHeight: maxHeight)
        } catch {
            return nil
        }
        guard raw != 0 else { return nil }

        self.handle = ImageHandle(id: raw)
        self.path = path
        self.decodeSize = decodeSize
        self.resourceHostHandle = resourceHostHandle
        self.resourceLifetime = runtimeHost.resourceLifetime
    }

    /// Register an image given by a path *or* a `data:` URI.
    ///
    /// Callers receive icon strings from applications and desktop entries and
    /// cannot know which they hold, so deciding here means no caller has to.
    package convenience init?(
        source: String, decodeSize: Size,
        resourceHostHandle: UInt64,
        runtimeHost: LayerRuntimeHost
    ) {
        if let uri = DataURI.parse(source) {
            self.init(
                encoded: uri.bytes, decodeSize: decodeSize,
                resourceHostHandle: resourceHostHandle,
                runtimeHost: runtimeHost)
        } else {
            self.init(
                path: source, decodeSize: decodeSize,
                resourceHostHandle: resourceHostHandle,
                runtimeHost: runtimeHost)
        }
    }

    /// Register encoded bytes already in memory.
    package init?(
        encoded bytes: [UInt8], decodeSize: Size,
        resourceHostHandle: UInt64,
        runtimeHost: LayerRuntimeHost
    ) {
        guard !bytes.isEmpty, resourceHostHandle != 0 else { return nil }
        let registrar = runtimeHost.operations.imageRegistrar
        let maxWidth = ImageResource.pixelBound(decodeSize.width)
        let maxHeight = ImageResource.pixelBound(decodeSize.height)
        guard maxWidth > 0, maxHeight > 0 else { return nil }

        let raw: UInt64
        do {
            raw = try registrar.register(
                encoded: bytes,
                maxWidth: maxWidth,
                maxHeight: maxHeight)
        } catch {
            return nil
        }
        guard raw != 0 else { return nil }

        self.handle = ImageHandle(id: raw)
        self.path = ""
        self.decodeSize = decodeSize
        self.resourceHostHandle = resourceHostHandle
        self.resourceLifetime = runtimeHost.resourceLifetime
    }

    /// Register decoded pixels, as notifications deliver them over D-Bus.
    ///
    /// Decode bounds do not apply: the sender already chose the size, and there
    /// is nothing left to decode.
    package init?(
        pixels: [UInt8], width: Int, height: Int, rowStride: Int? = nil,
        order: PixelChannelOrder, isPremultiplied: Bool = false,
        resourceHostHandle: UInt64,
        runtimeHost: LayerRuntimeHost
    ) {
        guard !pixels.isEmpty, width > 0, height > 0, resourceHostHandle != 0 else { return nil }
        let registrar = runtimeHost.operations.imageRegistrar

        let stride = rowStride ?? (width * order.sourceBytesPerPixel)
        let raw: UInt64
        do {
            raw = try registrar.register(
                pixels: pixels,
                width: UInt32(width), height: UInt32(height),
                rowStride: UInt32(stride), order: order,
                isPremultiplied: isPremultiplied)
        } catch {
            return nil
        }
        guard raw != 0 else { return nil }

        self.handle = ImageHandle(id: raw)
        self.path = ""
        self.decodeSize = Size(width: Double(width), height: Double(height))
        self.pixelSize = decodeSize
        self.resourceHostHandle = resourceHostHandle
        self.resourceLifetime = runtimeHost.resourceLifetime
    }

    /// An image of pixels already in memory, for a picture the application
    /// computes itself: pixel art, a chart or a decoded frame.
    ///
    /// The image never changes, as a `CGImage` never does. To show other
    /// pixels, make another image and assign it where this one was shown.
    /// Dropping the last reference releases it.
    ///
    /// `pixels` holds `height` rows, each starting `rowStride` bytes after the
    /// one before and holding `width` pixels in `order`. A nil stride packs
    /// the rows. Color is sRGB, with alpha straight unless `isPremultiplied`.
    /// Returns nil for an empty size, too few bytes or a context whose host
    /// takes no images. Show it through `ImageView.resource` or draw its
    /// `handle`, with `InterpolationQuality.none` to keep enlarged pixels flat.
    public convenience init?(
        pixels: [UInt8], width: Int, height: Int, rowStride: Int? = nil,
        order: PixelChannelOrder = .rgba, isPremultiplied: Bool = false,
        context: UIContext
    ) {
        let row = width.multipliedReportingOverflow(by: order.sourceBytesPerPixel)
        guard width > 0, height > 0, !row.overflow, let count = UInt32(exactly: row.partialValue)
        else { return nil }
        let stride = rowStride ?? row.partialValue
        let rows = stride.multipliedReportingOverflow(by: height - 1)
        guard stride >= Int(count), UInt32(exactly: stride) != nil, !rows.overflow,
            pixels.count - Int(count) >= rows.partialValue
        else { return nil }
        self.init(
            pixels: pixels, width: width, height: height, rowStride: stride, order: order,
            isPremultiplied: isPremultiplied, resourceHostHandle: context.resourceHostHandle,
            runtimeHost: context.runtimeHost)
    }

    /// A non-integral or non-positive size is unbounded. Rounding up rather than
    /// down keeps a half-pixel layout from decoding one pixel short and
    /// upscaling to cover the gap.
    static func pixelBound(_ value: Double) -> UInt32 {
        guard value.isFinite, value > 0 else { return 0 }
        return UInt32(min(value.rounded(.up), Double(UInt32.max)))
    }

    deinit {
        resourceLifetime.lifecycle.imageLifecycle.release(
            resourceHostHandle: resourceHostHandle, handle: handle.id)
    }
}
