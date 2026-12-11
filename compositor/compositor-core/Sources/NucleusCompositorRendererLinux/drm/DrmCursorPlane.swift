// Per-output hardware KMS cursor plane.
//
// A GBM cursor BO (linear ARGB8888, GBM_BO_USE_CURSOR | GBM_BO_USE_WRITE) with a
// KMS framebuffer over it, double-buffered so a cursor-image change never overwrites
// the BO the kernel is still scanning. The image is CPU-uploaded (packed into the
// BO's stride via `packCursorPixels`, written with `gbm_bo_write`), so there is no
// Vulkan import here — this is the light, compositor-owned path, distinct from the
// GPU-rendered scanout ring. The placement math (`cursorPlanePlacement`) and packing
// (`packCursorPixels`) live in DrmColorCursor.swift and are unit-tested; this owns
// the buffers and the KMS objects. `DrmOutput.addAtomicState` adds the cursor
// plane's atomic state, referencing this plane's `frontFbId` each commit.
//
// Image changes are rare (theme / shape); pointer motion re-places the plane every
// frame but needs no re-upload — the front fb id is stable until the next image.
//
// LIFETIME: each framebuffer retains its buffer object and the DRM device, and
// each buffer object retains the GBM device.

import NucleusCompositorDrmC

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
    private var buffers: [Buffer]
    private var frontIndex = 0
    private(set) var hasImage = false

    private init(
        planeId: UInt32, crtcId: UInt32, props: CursorPlaneProps,
        width: UInt32, height: UInt32, buffers: [Buffer]
    ) {
        self.planeId = planeId
        self.crtcId = crtcId
        self.props = props
        self.width = width
        self.height = height
        self.buffers = buffers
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
                let created = unsafe gbm_bo_create_with_modifiers2(
                    gbm.handle, width, height, drmFormatARGB8888, &linear, 1,
                    GBM_BO_USE_CURSOR.rawValue | GBM_BO_USE_WRITE.rawValue
                )
            else {
                rendererDrmLog.error(
                    "cursor plane \(planeId): linear BO allocation failed errno=\(rendererErrno())")
                return nil
            }
            let bo = unsafe GbmBuffer(adopting: created, device: gbm)
            let handle = unsafe gbm_bo_get_handle_for_plane(bo.handle, 0).u32
            let stride = unsafe gbm_bo_get_stride(bo.handle)
            guard
                let framebuffer = DrmFramebuffer(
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

    /// The framebuffer id the next atomic commit should scan out for the cursor, or 0
    /// until an image has been uploaded (the plane stays cleared).
    var frontFbId: UInt32 { hasImage ? buffers[frontIndex].framebuffer.id : 0 }

    /// Upload a new cursor image into the back buffer and swap it to front. `pixels`
    /// is tightly-packed ARGB8888 of `srcWidth × srcHeight`; it is clamped/padded into
    /// the BO's stride by `packCursorPixels`. Writing the back buffer (not the scanned
    /// front) means the swap never tears the currently-displayed cursor.
    func upload(pixels: [UInt8], srcWidth: Int, srcHeight: Int) {
        let backIndex = (frontIndex + 1) % buffers.count
        let back = buffers[backIndex]
        let packed = packCursorPixels(
            source: pixels, sourceWidth: srcWidth, sourceHeight: srcHeight,
            destinationStride: Int(back.stride),
            destinationWidth: Int(width), destinationHeight: Int(height))
        packed.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = unsafe gbm_bo_write(back.bo.handle, base, raw.count)
            }
        }
        frontIndex = backIndex
        hasImage = true
    }

    /// Compute this plane's placement for the atomic commit from the live pointer
    /// position, or nil when the pointer is off this output (the plane is cleared). The
    /// BO size is used for src/crtc extent so the whole plane is presented with the
    /// image packed top-left and the theme hotspot applied.
    func placement(
        outputRect: OutputRect, fractionalScale: Double,
        cursorX: Double, cursorY: Double, hotspotX: Int32, hotspotY: Int32
    ) -> CursorPlacement? {
        cursorPlanePlacement(
            rect: outputRect, fractionalScale: fractionalScale,
            cursorX: cursorX, cursorY: cursorY,
            hotspotX: hotspotX, hotspotY: hotspotY,
            width: width, height: height)
    }
}
