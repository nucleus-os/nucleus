// wl_pointer.set_cursor — client-provided cursor surfaces.
//
// A client names a wl_surface as its cursor (plus a hotspot); the surface's committed
// buffer is the cursor image, updated on every commit (animated cursors). The
// compositor reads the surface's pixels and feeds them to the global cursor model,
// which drives the hardware cursor plane (the same path the theme/shape cursors use).
// SHM cursor buffers are copied directly. Imported dmabuf cursor buffers are read back
// through the renderer's registered-texture seam.
//
// A client's choice, whether a surface, a named shape or no cursor, holds while the
// pointer is over that client. Once it is over anything else InputDispatch drops the
// choice and resolves the cursor again, so nothing a client left behind stays, and
// later commits to its cursor surface no longer touch the cursor.

import Glibc
import struct BitmeadowGraphics.BufferPixelSize
import enum BitmeadowGraphics.SurfaceAlpha
internal import CompositorServer
import WaylandServer
import WaylandServerDispatch

/// The cursor the client under the pointer chose, and which cursor shows.
/// Main-actor: set/read on the single compositor thread.
@MainActor
final class PointerCursorSurface {
    /// What a client chose for its cursor.
    enum Choice: Equatable {
        case none
        case hidden
        case shape(String)
        case surface(UInt32)
    }

    private let server: BitmeadowCompositorServer
    private(set) var choice = Choice.none
    /// The client that chose.
    private(set) var client: WaylandClientID?
    /// The cursor that shows. Whatever changes the cursor records it here: a
    /// resolved cursor equal to it is not applied again.
    var shown: CursorIntent?
    /// The wire id of the surface acting as the cursor, or 0 when none is bound.
    var surfaceId: UInt32 {
        if case .surface(let id) = choice { return id }
        return 0
    }
    private(set) var hotspotX: Int32 = 0
    private(set) var hotspotY: Int32 = 0
    /// The read whose pixels become the cursor; an answer to any other is
    /// stale.
    private var pendingReadID: UInt64?

    init(server: BitmeadowCompositorServer) {
        self.server = server
    }

    func bind(
        surfaceId: UInt32, hotspotX: Int32, hotspotY: Int32, client: WaylandClientID? = nil
    ) {
        choose(.surface(surfaceId), by: client)
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
    }

    /// `client` chose its cursor and the caller shows it.
    func choose(_ choice: Choice, by client: WaylandClientID?) {
        cancelPendingRead()
        self.choice = choice
        self.client = client
        shown = .client
    }

    /// Drop the client's choice. Does not itself change the cursor image: the
    /// caller resolves the cursor again.
    func clear() {
        cancelPendingRead()
        choice = .none
        client = nil
    }

    /// The pointer is over `client`, or over none. Another's choice is over.
    func pointerIsOver(_ client: WaylandClientID?) {
        if choice != .none, client == nil || client != self.client { clear() }
    }

    /// Show the client's choice again.
    func showChoice(from compositor: WlCompositor) {
        switch choice {
        case .none: break
        case .hidden: server.cursor.hide()
        case .shape(let name): server.policy?.cursorApplyNamed(name)
        case .surface: reapplyCurrent(from: compositor)
        }
    }

    func unbind(surfaceID: UInt32) {
        if surfaceId == surfaceID { clear() }
    }

    /// `wl_surface.offset` moves the cursor surface relative to its previous
    /// buffer, so the hotspot moves by the inverse delta on the same commit.
    func applyCommittedOffset(
        surfaceID: UInt32,
        x: Int32,
        y: Int32
    ) {
        guard surfaceId == surfaceID else { return }
        hotspotX = Int32(clamping: Int64(hotspotX) - Int64(x))
        hotspotY = Int32(clamping: Int64(hotspotY) - Int64(y))
    }

    @discardableResult
    func reapplyCurrent(from compositor: WlCompositor) -> Bool {
        guard surfaceId != 0, let surface = compositor.surface(id: surfaceId) else { return false }
        applyCommittedImage(surface)
        return true
    }

    /// Realize surface `surfaceId`'s committed SHM buffer as the cursor image with the
    /// bound hotspot. No-op if it is not the bound cursor surface, has no SHM buffer, or
    /// the format is not a 32-bit ARGB/XRGB variant.
    func applyCommittedImage(_ surface: WlSurface) {
        guard surface.objectId == surfaceId, surfaceId != 0 else { return }
        cancelPendingRead()
        if let shm = surface.committedCursorImage() {
            var pixels = shm.pixels
            Self.premultiply(&pixels, from: surface.aux.representation.alpha)
            show(pixels, width: shm.width, height: shm.height, from: surface)
            return
        }
        let clientSurfaceID = surface.renderClientSurfaceID
        guard clientSurfaceID != 0,
            let service = server.renderService
        else { return }
        let id = server.makeRenderRequestID()
        pendingReadID = id
        service.beginReadSurface(id, clientSurfaceID: clientSurfaceID) {
            [weak self, weak surface] capture in
            guard let self, self.pendingReadID == id else { return }
            self.pendingReadID = nil
            guard let surface,
                surface.objectId == self.surfaceId,
                surface.renderClientSurfaceID == clientSurfaceID,
                let capture,
                let width = UInt32(exactly: capture.width),
                let height = UInt32(exactly: capture.height)
            else { return }
            self.show(capture.pixels, width: width, height: height, from: surface)
            self.server.updateCursor()
        }
    }

    /// Show the buffer's `pixels` upright at the size `surface` has in points,
    /// whatever the scale of its buffer. The hot spot is in its client's units.
    private func show(
        _ pixels: [UInt8], width: UInt32, height: UInt32, from surface: WlSurface
    ) {
        let buffer = BufferPixelSize(width: width, height: height)
        let size = surface.logicalSize(ofBuffer: buffer)
        let shown = surface.mapping(ofBuffer: buffer).uprightPixels(pixels)
        let scale = surface.clientScale
        server.cursor.setImage(
            CursorImage(
                pixels: shown.pixels, width: shown.width, height: shown.height,
                pointWidth: size.width,
                pointHeight: size.height, hotSpotX: Double(hotspotX) / scale,
                hotSpotY: Double(hotspotY) / scale))
    }

    /// Tell the cursor's surface which display it is on, whose scale its
    /// client draws it for.
    func followPointer(in compositor: WlCompositor) {
        guard surfaceId != 0, let surface = compositor.surface(id: surfaceId) else { return }
        let output = server.displayOutputForPoint(
            x: server.events.cursorX, y: server.events.cursorY)
        if output != 0 { surface.updateEnteredOutputs([output]) }
    }

    private func cancelPendingRead() {
        guard let pendingReadID else { return }
        server.renderService?.cancelReadSurface(pendingReadID)
        self.pendingReadID = nil
    }

    static func cursorImage(from snapshot: WaylandShmSnapshot)
        -> (pixels: [UInt8], width: UInt32, height: UInt32)
    {
        let metadata = snapshot.metadata
        var pixels = snapshot.withPixels { bytes in
            repackTightARGB(
                source: bytes, width: metadata.width, height: metadata.height,
                sourceStride: metadata.stride)
        }
        if metadata.format == 1 { forceOpaque(&pixels) }
        return (pixels, UInt32(metadata.width), UInt32(metadata.height))
    }

    /// The cursor plane samples ARGB directly, including XRGB's unused byte.
    nonisolated static func forceOpaque(_ pixels: inout [UInt8]) {
        for index in stride(from: 3, to: pixels.count, by: 4) { pixels[index] = 255 }
    }

    /// Turn sRGB ARGB pixels whose color channels hold what `alpha` says into
    /// encoded colors times alpha, which the cursor plane blends.
    nonisolated static func premultiply(_ pixels: inout [UInt8], from alpha: SurfaceAlpha) {
        guard alpha != .premultiplied else { return }
        for pixel in stride(from: 0, to: pixels.count - 3, by: 4) where pixels[pixel + 3] < 255 {
            let coverage = Float(pixels[pixel + 3]) / 255
            for channel in pixel..<(pixel + 3) {
                var color = Float(pixels[channel]) / 255
                if alpha == .premultipliedLight, coverage > 0 {
                    let light =
                        color <= 0.04045 ? color / 12.92 : powf((color + 0.055) / 1.055, 2.4)
                    let whole = min(light / coverage, 1)
                    color =
                        whole <= 0.0031308
                        ? whole * 12.92 : 1.055 * powf(whole, 1 / 2.4) - 0.055
                }
                pixels[channel] = UInt8((color * coverage * 255).rounded())
            }
        }
    }

    /// Repack a `width`×`height` ARGB8888 source with `sourceStride` bytes per row into a
    /// tightly-packed `width*height*4` buffer, stripping stride padding. Copies one full
    /// `width*4`-byte row per line, clamped to the source length; short/degenerate inputs
    /// yield a zero-filled buffer of the correct size (never over-reads).
    nonisolated static func repackTightARGB(
        source: borrowing Span<UInt8>, width: Int, height: Int, sourceStride: Int
    ) -> [UInt8] {
        let rowBytes = width * 4
        var out = [UInt8](repeating: 0, count: max(0, rowBytes * height))
        guard width > 0, height > 0, sourceStride >= rowBytes else { return out }
        for row in 0..<height {
            let sourceOffset = row * sourceStride
            guard sourceOffset + rowBytes <= source.count else { break }
            let destinationOffset = row * rowBytes
            for index in 0..<rowBytes {
                out[destinationOffset + index] = source[sourceOffset + index]
            }
        }
        return out
    }
}
