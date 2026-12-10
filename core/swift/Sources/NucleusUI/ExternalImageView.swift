// A view whose content is frames a producer outside the UI renderer draws on
// the renderer's GPU. The view composites them in the layer tree like any other
// content: siblings before it in z-order draw beneath, later siblings and its
// own subviews above.
//
// The view itself is backend-neutral. It owns one client surface, allocated
// from the host's external-image service when the first frame arrives and
// returned when the view leaves its hierarchy. A backend module supplies the
// frame type and the call that presents it (`MetalImageFrame` on Apple
// platforms); that call imports the frame into the surface through the same
// service and then marks the view's content changed here, so the next
// publication damages the layer and the renderer samples the new frame.
//
// A frame's pixel size must equal `pixelSize`, the view's bounds in backing
// pixels, so composition never resamples. A producer paces itself with
// `requestFrames(_:)` and re-reads `pixelSize` each frame.

/// The host side of external images: client surfaces the renderer composites
/// by id. A backend refines it with the call that imports its frame type.
@MainActor
package protocol ExternalImageService: AnyObject {
    /// Allocate a client surface. Returns a nonzero id.
    func makeSurface() -> UInt64
    /// Return a surface. Its current frame is released to its producer once
    /// the last composition that sampled it completes.
    func releaseSurface(_ surfaceID: UInt64)
}

/// Why a frame was not presented.
public enum ExternalImageError: Error, Sendable, Equatable {
    /// The view is not in a scene whose host composites external images.
    case unavailable
    /// The view has no backing pixels to fill: it is empty or has no backing
    /// scale yet.
    case noPixels
    /// The frame's size differs from the view's `pixelSize`.
    case sizeMismatch(expected: ExternalImageView.PixelSize, actual: ExternalImageView.PixelSize)
    /// The frame belongs to another device or its texture cannot be sampled.
    case rejected
}

public final class ExternalImageView: View, ~Sendable {
    isolated deinit {}

    /// A size in backing pixels.
    public struct PixelSize: Sendable, Equatable, Hashable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    private var surfaceID: UInt64 = 0
    private var frameGeneration: UInt64 = 0

    public override init() {
        super.init()
    }

    /// The pixel size a frame must have: the view's bounds at its window's
    /// backing scale, rounded to whole pixels. Nil before the view has a size
    /// and a backing scale.
    public var pixelSize: PixelSize? {
        guard let scale = window?.surfaceAssociation?.transform.backingScaleFactor
        else { return nil }
        let factor = Double(scale.value)
        let width = Int((bounds.size.width * factor).rounded())
        let height = Int((bounds.size.height * factor).rounded())
        guard width > 0, height > 0 else { return nil }
        return PixelSize(width: width, height: height)
    }

    /// The host service this view's frames go through, when its scene's host
    /// composites external images.
    package var externalImageService: (any ExternalImageService)? {
        uiContext.services.externalImages
    }

    /// The surface the next frame imports into, allocated on first use.
    package func surfaceForPresentation() throws(ExternalImageError) -> UInt64 {
        guard let service = externalImageService else { throw .unavailable }
        if surfaceID == 0 {
            surfaceID = service.makeSurface()
        }
        return surfaceID
    }

    /// The pixel size `frame` must have, or the reason none fits.
    package func validatePixelSize(_ actual: PixelSize) throws(ExternalImageError) {
        guard let expected = pixelSize else { throw .noPixels }
        guard actual == expected else {
            throw .sizeMismatch(expected: expected, actual: actual)
        }
    }

    /// A frame was imported into the surface: publish the layer with its
    /// content damaged so the renderer samples it.
    package func frameDidArrive() {
        frameGeneration &+= 1
        externalLayerFrame = ExternalLayerFrame(
            surfaceID: surfaceID, generation: frameGeneration)
        recordMutation(.content)
    }

    public override func retainedHierarchyWillDetach() {
        if surfaceID != 0 {
            externalImageService?.releaseSurface(surfaceID)
            surfaceID = 0
            externalLayerFrame = nil
            recordMutation(.content)
        }
        super.retainedHierarchyWillDetach()
    }
}

/// The external frame a view's layer displays. A new generation of the same
/// surface republishes the layer's content with full damage.
package struct ExternalLayerFrame: Sendable, Equatable {
    package var surfaceID: UInt64
    package var generation: UInt64

    package init(surfaceID: UInt64, generation: UInt64) {
        self.surfaceID = surfaceID
        self.generation = generation
    }
}
