// The Mac host's external-image surfaces. A surface is a client surface of the
// shared render core, and a frame imports into it as a `MetalClientImage`, so
// external views composite through the same registry, waits, and retirement
// as every other client texture. Presenting a frame publishes the view's
// content change, and that commit asks the scene's window for a frame.

#if os(macOS)
import Metal
import NucleusMetal
import Renderer
import RendererMetal
import NucleusUI

@MainActor
final class MacExternalImages: MetalExternalImageService {
    private let executor: MacRenderExecutor
    private var nextID: UInt64 = 1
    let device: any MTLDevice
    /// Cleared at shutdown, after which the core no longer accepts frames and
    /// views leaving their hierarchy have nothing to return.
    private var isActive = true

    init(device: any MTLDevice, executor: MacRenderExecutor) {
        self.device = device
        self.executor = executor
    }

    func makeSurface() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    func releaseSurface(_ surfaceID: UInt64) {
        guard isActive, surfaceID != 0 else { return }
        executor.send(.release(surfaceID))
    }

    func present(_ frame: MetalImageFrame, on surfaceID: UInt64) -> Bool {
        guard isActive, surfaceID != 0 else { return false }
        guard frame.texture.device.registryID == device.registryID else { return false }
        return executor.send(
            .image(
                surfaceID,
                MetalClientImage(
                    texture: frame.texture, event: frame.event,
                    readyValue: frame.readyValue, releaseValue: frame.releaseValue)))
    }

    func invalidate() {
        isActive = false
    }
}
#endif
