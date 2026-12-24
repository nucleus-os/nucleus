import CompositorServerTypes
import WaylandServer
import WaylandServerDispatch

@testable import CompositorWaylandRuntime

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
    var image: WaylandShmSnapshot?

    init(compositor: WlCompositor, width: Int, height: Int) {
        self.compositor = compositor
        self.width = width
        self.height = height
        pattern = (0..<(width * height * 4)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 12)) }
    }

    func surfaceCommitted(_ commit: SurfaceCommit) {
        guard commit.bufferAttached,
            let surface = compositor.surface(id: commit.surfaceID.rawValue),
            let image = surface.currentShmSnapshot
        else { return }
        self.image = image
        imports += 1
        surface.releaseCurrentBufferImmediately()
    }

    func surfaceDestroyed(surfaceID: WlSurfaceID, clientSurfaceID: UInt32) {}

    func surfaceOutputsChanged(_ surface: WlSurface) {}

    func surfaceChildrenMoved(_ surface: WlSurface) {}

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
        guard let owner = buffer.retainedSemanticOwner(as: WaylandShmBuffer.self) else {
            return nil
        }
        nextID += 1
        let id = nextID
        let bytes = pattern
        guard
            let cancel = owner.write(
                width: width, height: height, sourceStride: stride,
                rows: { $0(bytes.span) },
                finished: { [weak self] ok in
                    self?.pending[id] = nil
                    if ok { self?.captures += 1 }
                    completion(
                        ScreencopyResult(ok: ok, tvSecHi: 0, tvSecLo: 1, tvNsec: 0, flags: 0))
                })
        else { return nil }
        pending[id] = cancel
        return id
    }

    private var nextID: UInt64 = 0
    private var pending: [UInt64: @MainActor () -> Void] = [:]

    func screencopyCancelCapture(_ requestID: UInt64) {
        pending.removeValue(forKey: requestID)?()
    }
}
