// Shared Metal frames for `ExternalImageView`. A producer renders into a texture it
// creates on `metalDevice`, on its own command queue, and signals a shared event
// when the render completes. Composition waits on that ready value on the GPU,
// so the producer commits without waiting on the CPU. When the last composition
// that sampled the frame completes, the renderer signals the release value; the
// producer writes the texture again only after it observes that value.

#if canImport(Metal)
public import Metal
public import BitmeadowUI

/// One frame a producer hands to an `ExternalImageView`.
public struct MetalImageFrame {
    /// The rendered image, created on the view's `metalDevice`. Its size must
    /// equal the view's `pixelSize`. It is a two-dimensional texture that
    /// shaders can read, of 8 bits a channel in RGBA or BGRA order, sRGB or
    /// not, of 10 bits a color channel in either order, or `rgba16Float`.
    public var texture: any MTLTexture
    /// The event that orders the frame against composition, created on the
    /// same device.
    public var event: any MTLSharedEvent
    /// The value `event` reaches once the producer's render completes.
    public var readyValue: UInt64
    /// The value the renderer signals on `event` once no composition will
    /// sample the texture again.
    public var releaseValue: UInt64

    public init(
        texture: any MTLTexture,
        event: any MTLSharedEvent,
        readyValue: UInt64,
        releaseValue: UInt64
    ) {
        self.texture = texture
        self.event = event
        self.readyValue = readyValue
        self.releaseValue = releaseValue
    }
}

/// An external-image service whose renderer composites on Metal.
@MainActor
package protocol MetalExternalImageService: ExternalImageService {
    /// The device frames must be created on.
    var device: any MTLDevice { get }
    /// Import `frame` as `surfaceID`'s content, retiring the previous frame.
    /// Returns false when the frame cannot be sampled on this device.
    func present(_ frame: MetalImageFrame, on surfaceID: UInt64) -> Bool
}

extension ExternalImageView {
    /// The device a producer creates its textures and events on, or nil when
    /// the view's scene does not composite Metal frames.
    public var metalDevice: (any MTLDevice)? {
        metalService?.device
    }

    /// Display `frame` from the next composition on.
    ///
    /// On success the view owns the frame until the renderer signals its
    /// release value. On failure the frame was not taken, and the producer may
    /// reuse the texture at once.
    public func present(_ frame: MetalImageFrame) throws(ExternalImageError) {
        guard let service = metalService else { throw .unavailable }
        try validatePixelSize(
            PixelSize(width: frame.texture.width, height: frame.texture.height))
        let surfaceID = try surfaceForPresentation()
        guard service.present(frame, on: surfaceID) else { throw .rejected }
        frameDidArrive()
    }

    private var metalService: (any MetalExternalImageService)? {
        externalImageService as? any MetalExternalImageService
    }
}
#endif
