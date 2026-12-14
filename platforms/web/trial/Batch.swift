import NucleusFramePlanning
import NucleusGraphics
import NucleusRenderModel

#if LINK_GRAPHITE
import TrialDraw

@_expose(wasm, "render")
@c(render)
public func render(_ scale: Int32) -> Int32 {
    draw(batch(scale))
}
#endif

// The low bytes carry the paint extent, the high bytes the premultiplied red texel.
@_expose(wasm, "batch")
@c(batch)
public func batch(_ scale: Int32) -> UInt32 {
    precondition(scale == 1 || scale == 2)
    let request = prepare(scene()).resourceSummary.paintRequests[0]
    let paint = request.production(
        content: PaintContentStore.Content(
            commands: [PaintCommand(kind: .image, blend: .src, w: 8, h: 6, imageHandle: 9)],
            width: 8, height: 6), scale: Float(scale))
    precondition(paint.content.imageDependencies == [9])
    return UInt32(UInt8(paint.width)) | (UInt32(UInt8(paint.height)) << 8) | 0x8080_0000
}
