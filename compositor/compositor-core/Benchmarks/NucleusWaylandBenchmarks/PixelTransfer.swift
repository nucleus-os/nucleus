import NucleusCompositorServerTypes
import WaylandServer
import WaylandServerDispatch

@testable import NucleusCompositorWaylandRuntime

/// CPU endpoint for the protocol benchmark. Full desktop measurements include
/// GPU upload, output composition and presentation separately.
@MainActor
final class PixelTransfer: SurfaceSceneDelegate, ScreencopyDelegate {
    let width: Int
    let height: Int
    var stride: Int { width * 4 }
    var byteCount: Int { stride * height }
    private let compositor: WlCompositor
    private(set) var imports = 0
    private(set) var captures = 0
    let pattern: [UInt8]
    private(set) var pixels: [UInt8]

    init(compositor: WlCompositor, width: Int, height: Int) {
        self.compositor = compositor
        self.width = width
        self.height = height
        pattern = (0..<(width * height * 4)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 12)) }
        pixels = pattern
    }

    func surfaceCommitted(_ commit: SurfaceCommit) {
        guard commit.bufferAttached, let buffer = commit.buffer,
            let copy = try? buffer.withShmBytes({ _, source in source.copiedBytes() }),
            copy.count == self.byteCount
        else { return }
        pixels = copy
        imports += 1
        compositor.surface(id: commit.surfaceID.rawValue)?.releaseCurrentBufferImmediately()
    }

    func surfaceDestroyed(surfaceID: WlSurfaceID, iosurfaceID: UInt32) {}

    func screencopyConfiguration(output: WlOutput?, region: WlRect?) -> ScreencopyConfiguration? {
        ScreencopyConfiguration(
            params: ScreencopyParams(
                shmFormat: 1, width: UInt32(self.width), height: UInt32(self.height),
                stride: UInt32(self.stride), drmFourcc: 0x3432_5258),
            sourceRegion: nil)
    }

    func screencopyCapture(
        output: WlOutput?, configuration: ScreencopyConfiguration, overlayCursor: Bool,
        buffer: WaylandResourceReference<WlBufferServer>, withDamage: Bool,
        previous: OutputCaptureMark?,
        completion: @escaping @MainActor (ScreencopyResult) -> Void
    ) -> UInt64? {
        let ok =
            (try? buffer.withMutableShmBytes { _, destination in
                destination.copyRows(
                    from: pixels, sourceOffset: 0, sourceStride: self.stride,
                    destinationStride: self.stride, rowBytes: self.stride, rowCount: self.height)
            }) == true
        if ok { captures += 1 }
        completion(ScreencopyResult(ok: ok, tvSecHi: 0, tvSecLo: 1, tvNsec: 0, flags: 0))
        return nil
    }

    func screencopyCancelCapture(_ requestID: UInt64) {}
}
