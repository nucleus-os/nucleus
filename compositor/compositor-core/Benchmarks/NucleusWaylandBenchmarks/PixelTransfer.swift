import NucleusCompositorServerTypes
import WaylandServer
import WaylandServerDispatch

@testable import NucleusCompositorWaylandRuntime

/// CPU endpoint for the protocol benchmark. Full desktop measurements include
/// GPU upload, output composition and presentation separately.
@MainActor
final class PixelTransfer: SurfaceSceneDelegate, ScreencopyDelegate {
    static let width = 640
    static let height = 360
    static let stride = width * 4
    static let byteCount = stride * height
    private let compositor: WlCompositor
    private(set) var imports = 0
    private(set) var captures = 0
    static let pattern = (0..<byteCount).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 12)) }
    private(set) var pixels = pattern

    init(compositor: WlCompositor) { self.compositor = compositor }

    func surfaceCommitted(_ commit: SurfaceCommit) {
        guard commit.bufferAttached, let buffer = commit.buffer,
            let copy = try? buffer.withShmBytes({ _, source in source.copiedBytes() }),
            copy.count == Self.byteCount
        else { return }
        pixels = copy
        imports += 1
        compositor.surface(id: commit.surfaceID.rawValue)?.releaseCurrentBufferImmediately()
    }

    func surfaceDestroyed(surfaceID: WlSurfaceID, iosurfaceID: UInt32) {}

    func screencopyConfiguration(output: WlOutput?, region: WlRect?) -> ScreencopyConfiguration? {
        ScreencopyConfiguration(
            params: ScreencopyParams(
                shmFormat: 1, width: UInt32(Self.width), height: UInt32(Self.height),
                stride: UInt32(Self.stride), drmFourcc: 0x3432_5258),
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
                    from: pixels, sourceOffset: 0, sourceStride: Self.stride,
                    destinationStride: Self.stride, rowBytes: Self.stride, rowCount: Self.height)
            }) == true
        if ok { captures += 1 }
        completion(ScreencopyResult(ok: ok, tvSecHi: 0, tvSecLo: 1, tvNsec: 0, flags: 0))
        return nil
    }

    func screencopyCancelCapture(_ requestID: UInt64) {}
}
