internal import BitmeadowRendering
// Per-output hardware KMS cursor plane.
//
// A GBM cursor BO (linear ARGB8888, GBM_BO_USE_CURSOR | GBM_BO_USE_WRITE) with a
// KMS framebuffer over it, double-buffered so a cursor-image change never overwrites
// the BO the kernel is still scanning. The image is CPU-uploaded (packed into the
// BO's stride via `packCursorPixels`, written with `gbm_bo_write`), so there is no
// Vulkan import here — this is the light, compositor-owned path, distinct from the
// GPU-rendered scanout ring. The placement math (`cursorPlanePlacement`) and packing
// (`packCursorPixels`) live in DrmColorCursor.swift and are unit-tested; this owns
// the buffers and the KMS objects. Upload only the newest image when a
// commit can use it. Motion reuses the prepared image.
//
// LIFETIME: each framebuffer retains its buffer object and the DRM device, and
// each buffer object retains the GBM device.

import CompositorDrmC
internal import FrameExecution

/// The next commit can reuse the last upload until the cursor changes.
/// KMS owns a separate reference for each pending or displayed image.
final class CursorImages<Buffer> {
    /// An image, and what it was converted with.
    struct Key: Equatable {
        var generation: UInt64
        var color: PlaneColorConversion?
    }

    private let pool: OutputBufferPool<Buffer>
    private var prepared: (key: Key, image: OutputBufferPool<Buffer>.Reservation)?

    init(_ buffers: [Buffer]) {
        pool = OutputBufferPool(buffers)
    }

    /// The buffer holding the cursor image `key` names, which `upload` writes
    /// when it is not the last one prepared.
    func image(
        of key: Key, upload: (Buffer) -> Bool
    ) -> OutputBufferPool<Buffer>.Reservation? {
        if let prepared, prepared.key == key { return prepared.image }
        prepared = nil
        guard let next = pool.reserve(), upload(next.buffer) else { return nil }
        prepared = (key, next)
        return next
    }
}

final class DrmCursorPlane {
    let planeId: UInt32
    let crtcId: UInt32
    let props: CursorPlaneProps
    /// The BO dimensions (the driver's max cursor size, e.g. 64×64). The image is
    /// packed top-left; the rest stays transparent.
    let width: UInt32
    let height: UInt32

    @safe private struct Buffer {
        let bo: GbmBuffer
        let framebuffer: DrmFramebuffer
        let stride: UInt32
    }
    private let images: CursorImages<Buffer>

    private init(
        planeId: UInt32, crtcId: UInt32, props: CursorPlaneProps,
        width: UInt32, height: UInt32, buffers: [Buffer]
    ) {
        self.planeId = planeId
        self.crtcId = crtcId
        self.props = props
        self.width = width
        self.height = height
        images = CursorImages(buffers)
    }

    /// Allocate a double-buffered cursor plane, or nil if the plane has no discovered
    /// props, does not take a linear ARGB8888 buffer, or any BO/fb allocation fails
    /// (the compositor then runs without a hardware cursor on this output).
    /// `planeFormats` is the plane's `IN_FORMATS`. The CPU writes the image, so the
    /// buffer is linear: the one layout both the CPU and the plane agree on.
    static func create(
        gbm: GbmDeviceLifetime, planeId: UInt32,
        planeFormats: FormatSet, crtcId: UInt32,
        props: CursorPlaneProps, width: UInt32, height: UInt32
    ) -> DrmCursorPlane? {
        guard planeId != 0, props.fbId != 0, width > 0, height > 0 else { return nil }
        guard cursorPlaneTakesLinearARGB8888(planeFormats) else {
            rendererDrmLog.info(
                "cursor plane \(planeId) takes no linear ARGB8888 buffer: \(planeFormats)")
            return nil
        }

        var buffers: [Buffer] = []
        for _ in 0..<2 {
            var linear = drmFormatModLinear
            guard
                let bo = unsafe gbm.makeBuffer({
                    unsafe gbm_bo_create_with_modifiers2(
                        $0, width, height, drmFormatARGB8888, &linear, 1,
                        GBM_BO_USE_CURSOR.rawValue | GBM_BO_USE_WRITE.rawValue)
                })
            else {
                rendererDrmLog.error(
                    "cursor plane \(planeId): linear BO allocation failed errno=\(rendererErrno())")
                return nil
            }
            let handle = unsafe gbm_bo_get_handle_for_plane(bo.handle, 0).u32
            let stride = unsafe gbm_bo_get_stride(bo.handle)
            guard
                let framebuffer = try? DrmFramebuffer(
                    device: gbm.drm, handleOwner: bo, width: width, height: height,
                    pixelFormat: drmFormatARGB8888,
                    handles: [handle], pitches: [stride], offsets: [0],
                    modifiers: [drmFormatModLinear]
                )
            else { return nil }
            buffers.append(Buffer(bo: bo, framebuffer: framebuffer, stride: stride))
        }

        return DrmCursorPlane(
            planeId: planeId, crtcId: crtcId, props: props,
            width: width, height: height, buffers: buffers)
    }

    /// `color` converts the image for a plane that blends in linear light.
    /// Nil when the plane cannot show the image, or not as a frame would.
    func prepare(_ image: OutputCursor, color: PlaneColorConversion?) -> DrmCursorCommit? {
        guard
            let placement = cursorPlanePlacement(
                x: image.x, y: image.y,
                imageWidth: image.width, imageHeight: image.height, width: width, height: height)
        else {
            rendererDrmLog.info(
                "cursor plane \(planeId): a \(image.width)x\(image.height) cursor exceeds \(width)x\(height)"
            )
            return nil
        }
        let reservation = images.image(
            of: .init(generation: image.generation, color: color)
        ) { buffer in
            var pixels = image.pixels
            if let color {
                guard
                    let converted = LinearCursor.pixels(
                        pixels, width: Int(image.width), height: Int(image.height), with: color)
                else {
                    rendererDrmLog.info(
                        "cursor plane \(planeId): a \(image.width)x\(image.height) cursor would show wrongly in linear light"
                    )
                    return false
                }
                pixels = converted
            }
            let packed = packCursorPixels(
                source: pixels, sourceWidth: Int(image.width),
                sourceHeight: Int(image.height),
                destinationStride: Int(buffer.stride),
                destinationWidth: Int(width), destinationHeight: Int(height))
            return packed.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return false }
                return unsafe gbm_bo_write(buffer.bo.handle, base, raw.count) == 0
            }
        }
        guard let reservation else { return nil }
        return .visible(
            fbId: reservation.buffer.framebuffer.id, placement: placement,
            reservation: reservation)
    }

}
