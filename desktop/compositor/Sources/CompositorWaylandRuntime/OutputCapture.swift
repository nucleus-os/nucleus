internal import BitmeadowRendering
// Output captures into client buffers: the one path wlr-screencopy and
// ext-image-copy-capture copy an output's frames through. A capture copies
// the output's next frame, or the next that changes what it shows, into a
// wl_shm or DMA-BUF wl_buffer, and reports when the frame showed and what
// changed since the frame the consumer copied before.

import CompositorServer
import LinuxPrimitives
import WaylandServer
import WaylandServerDispatch

/// A copy of an output's frame into a client buffer.
struct OutputCaptureRequest {
    var outputID: UInt64
    /// The output pixels copied, which the buffer matches in size; nil for
    /// the whole output.
    var sourceRegion: WlRect?
    var width: UInt32
    var height: UInt32
    var buffer: WaylandResourceReference<WlBufferServer>
    /// Whether the copy draws the cursor over the frame.
    var paintsCursor: Bool
    /// Whether the copy waits for a frame that changes what the output
    /// shows, or that moves the cursor it draws.
    var waitsForChange: Bool
    /// The consumer's previous copy of this output; damage is reported since
    /// it.
    var previous: OutputCaptureMark?
    /// The buffer's pixels that do not hold the previous copy; nil when none
    /// may.
    var stale: [WlRect]? = nil
}

/// What a consumer's copy of an output held: which frame, and where the
/// cursor it drew lay.
struct OutputCaptureMark: Equatable {
    var frame: UInt64
    /// The cursor's rectangle in output pixels; nil when none was drawn.
    var cursor: WlRect?
    var cursorGeneration: UInt64?
}

/// A finished output capture.
struct OutputCaptureResult {
    /// When the frame showed, on `CLOCK_MONOTONIC`.
    var presentationNs: UInt64
    var mark: OutputCaptureMark
    /// What changed since the consumer's previous copy, in buffer pixels; nil
    /// for the whole buffer.
    var damage: [WlRect]?
}

extension RouterRenderDriver {
    /// Copy `request.outputID`'s frame into `request.buffer`: a DMA-BUF in
    /// the frame's own GPU submission, or SHM from the GPU's readback.
    /// SHM writes start at copy completion. `completion` gets the
    /// result, or nil when the copy fails; it is never called from this call.
    /// Returns an id for `cancelOutputCapture`, or nil when refused.
    func captureOutput(
        _ request: OutputCaptureRequest,
        completion: @escaping @MainActor (OutputCaptureResult?) -> Void
    ) -> UInt64? {
        guard request.buffer.isLive, request.width > 0, request.height > 0 else { return nil }
        let sourceRegion = request.sourceRegion.map {
            RenderCaptureRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        let drawnCursor = DrawnCursor()
        let outputID = request.outputID
        var cursor: (@MainActor () -> OutputCursor?)?
        if request.paintsCursor {
            let server = server
            cursor = {
                let drawn = server.outputCursor(on: outputID)
                drawnCursor.value = drawn
                return drawn
            }
        }
        guard let destination = Self.captureDestination(request.buffer) else { return nil }
        var contents: RenderCopyContents?
        if let previous = request.previous, let stale = request.stale,
            request.sourceRegion == nil, case .dmabuf = destination
        {
            // The previous copy's cursor is not part of its frame.
            contents = RenderCopyContents(
                frame: previous.frame,
                stale: (stale + [previous.cursor].compactMap { $0 }).map {
                    RenderCaptureRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                })
        }
        let buffer = request.buffer
        let shm = buffer.retainedSemanticOwner(as: WaylandShmBuffer.self)
        let previous = request.previous
        let width = request.width
        let height = request.height
        let source = request.sourceRegion
        return frameCopies.copy(
            RenderFrameCopy(
                outputID: outputID, sourceRegion: sourceRegion, width: width, height: height,
                destination: destination, cursor: cursor?(),
                waitsForChange: request.waitsForChange, contents: contents),
            writeTo: shm, cursor: cursor
        ) { delivered in
            guard let delivered else { return completion(nil) }
            let mark = OutputCaptureMark(
                frame: delivered.frame,
                cursor: drawnCursor.value.map {
                    WlRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                }, cursorGeneration: drawnCursor.value?.generation)
            completion(
                OutputCaptureResult(
                    presentationNs: delivered.presentation?.presentationNs
                        ?? LinuxMonotonicClock.nowNanoseconds(),
                    mark: mark,
                    damage: Self.bufferDamage(
                        delivered, mark: mark, previous: previous, source: source,
                        width: width, height: height)))
        }
    }

    func cancelOutputCapture(_ id: UInt64) {
        frameCopies.cancel(id)
    }

    /// Copy the window `layers` describe, as it is now, into `buffer`, whose
    /// size is its pixel size. `completion` gets when the copy was taken, on
    /// `CLOCK_MONOTONIC`, or nil when it fails; it is never called from this
    /// call. Returns an id for `cancelWindowCapture`, or nil when refused.
    func captureWindow(
        _ layers: WindowCaptureLayers, into buffer: WaylandResourceReference<WlBufferServer>,
        completion: @escaping @MainActor (UInt64?) -> Void
    ) -> UInt64? {
        guard buffer.isLive,
            let destination = Self.captureDestination(buffer)
        else { return nil }
        let takenNs = LinuxMonotonicClock.nowNanoseconds()
        let shm = buffer.retainedSemanticOwner(as: WaylandShmBuffer.self)
        return frameCopies.copyLayers(
            RenderLayerCopy(
                contextID: layers.contextID, rootLayerID: layers.rootLayerID,
                outputID: layers.outputID, logicalX: layers.x, logicalY: layers.y,
                scale: layers.scale, width: layers.pixelWidth, height: layers.pixelHeight,
                destination: destination),
            writeTo: shm
        ) { delivered in
            completion(delivered == nil ? nil : takenNs)
        }
    }

    func cancelWindowCapture(_ id: UInt64) {
        frameCopies.cancel(id)
    }

    /// How a capture writes `buffer`: a DMA-BUF the GPU renders into, or
    /// SHM rows for the storage worker.
    private static func captureDestination(
        _ buffer: WaylandResourceReference<WlBufferServer>
    ) -> RenderFrameCopyDestination? {
        if let dmabuf = buffer.retainedSemanticOwner(as: DmabufBuffer.self) {
            return .dmabuf(dmabuf.contents)
        }
        return buffer.retainedSemanticOwner(as: WaylandShmBuffer.self) != nil ? .pixels : nil
    }

    /// What changed between `previous` and `mark` in the buffer's pixels: the
    /// frame's damage and the cursor's old and new places, clipped to the
    /// source and moved to the buffer's origin; nil for all of it.
    static func bufferDamage(
        _ delivered: DeliveredFrameCopy, mark: OutputCaptureMark,
        previous: OutputCaptureMark?, source: WlRect?, width: UInt32, height: UInt32
    ) -> [WlRect]? {
        guard let previous, var changed = delivered.damage(since: previous.frame) else {
            return nil
        }
        if previous.cursor != mark.cursor || previous.cursorGeneration != mark.cursorGeneration {
            changed += [previous.cursor, mark.cursor].compactMap {
                $0.map {
                    RenderCaptureRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                }
            }
        }
        let origin = (x: Int64(source?.x ?? 0), y: Int64(source?.y ?? 0))
        return changed.compactMap { rect in
            let x0 = max(Int64(rect.x) - origin.x, 0)
            let y0 = max(Int64(rect.y) - origin.y, 0)
            let x1 = min(Int64(rect.x) + Int64(rect.width) - origin.x, Int64(width))
            let y1 = min(Int64(rect.y) + Int64(rect.height) - origin.y, Int64(height))
            guard x1 > x0, y1 > y0 else { return nil }
            return WlRect(
                x: Int32(x0), y: Int32(y0), width: Int32(x1 - x0), height: Int32(y1 - y0))
        }
    }
}

/// The layers a capture of one window draws: its scene's root over its
/// frame, in logical points, at its output's scale.
struct WindowCaptureLayers: Equatable {
    var contextID: UInt32
    var rootLayerID: UInt64
    var outputID: UInt64
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var scale: Double

    /// The size in pixels the display shows the window at: the nearest whole
    /// ones, as the renderer aligns a layer at rest.
    var pixelWidth: UInt32 { UInt32(max(1, (width * scale).rounded())) }
    var pixelHeight: UInt32 { UInt32(max(1, (height * scale).rounded())) }
}

/// The cursor a capture last drew: the one it asked for, or the one a cursor
/// move drew instead.
@MainActor
private final class DrawnCursor {
    var value: OutputCursor?
}
