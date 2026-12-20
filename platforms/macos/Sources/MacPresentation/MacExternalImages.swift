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
    private let core: RenderCore<MetalRenderGPU>
    /// Cleared at shutdown, after which the core no longer accepts frames and
    /// views leaving their hierarchy have nothing to return.
    private var isActive = true

    init(core: RenderCore<MetalRenderGPU>) {
        self.core = core
    }

    /// The core belongs to this actor, so its release runs there.
    isolated deinit {}

    var device: any MTLDevice { core.gpu.device }

    func makeSurface() -> UInt64 {
        UInt64(core.allocSurfaceId())
    }

    func releaseSurface(_ surfaceID: UInt64) {
        guard isActive, surfaceID != 0 else { return }
        core.releaseSurfaceTexture(clientSurfaceID: surfaceID)
    }

    func present(_ frame: MetalImageFrame, on surfaceID: UInt64) -> Bool {
        guard isActive, surfaceID != 0 else { return false }
        return core.registerClientSurfaceImage(
            clientSurfaceID: surfaceID,
            image: MetalClientImage(
                texture: frame.texture, event: frame.event,
                readyValue: frame.readyValue, releaseValue: frame.releaseValue),
            width: UInt32(clamping: frame.texture.width),
            height: UInt32(clamping: frame.texture.height),
            contentGeneration: core.freshContentGeneration())
    }

    func invalidate() {
        isActive = false
    }
}
#endif
