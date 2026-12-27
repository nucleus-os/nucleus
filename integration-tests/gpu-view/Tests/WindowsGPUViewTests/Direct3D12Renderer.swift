import FrameExecution
import GPUViewTestSupport
import NucleusGPUView
import NucleusGraphics
import NucleusRendering
import NucleusUI
import RenderModel
import Renderer
import RendererD3D12
import SkiaGraphiteBridge

struct IgnoredWake: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// The Windows host's Direct3D 12 renderer, composing offscreen.
@MainActor
final class Direct3D12Renderer: GPUViewTestRenderer {
    private let core: RenderCore<D3D12RenderGPU>
    private let scene: ScenePublisher<D3D12RenderGPU>
    private let presenter: OffscreenPresenter
    private let service: Images

    init() throws {
        guard let gpu = D3D12RenderGPU(cacheDirectory: nil), let adapter = gpu.adapterIdentifier
        else { throw Unavailable(what: "Direct3D 12 device") }
        let host = SwiftResourceHost()
        guard
            let core = RenderCore(gpu: gpu, resourceHost: host, asyncRenderWakeSink: IgnoredWake())
        else { throw Unavailable(what: "render core") }
        self.core = core
        scene = ScenePublisher(
            store: RetainedTreeStore(resourceHost: host), core: core, wake: IgnoredWake())
        presenter = try OffscreenPresenter(gpu: gpu)
        service = Images(
            adapter: adapter,
            show: { surface, image in
                core.registerClientSurfaceImage(
                    clientSurfaceID: surface, image: image, width: UInt32(image.width),
                    height: UInt32(image.height),
                    contentGeneration: core.freshContentGeneration())
            }, release: { core.releaseSurfaceTexture(clientSurfaceID: $0) })
    }

    var images: any ExternalImageService { service }
    var store: RetainedTreeStore { scene.store }

    func attachOutput() {
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 32, logicalHeight: 32,
            pixelWidth: 64, pixelHeight: 64, fractionalScale: 2)
    }

    func capture() throws -> GPUViewTestPixels {
        guard scene.renderReady(backend: presenter) else { throw Unavailable(what: "frame") }
        let pixels = try presenter.pixels()
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        return GPUViewTestPixels(bytes: pixels, width: 64)
    }

    func shutDown() {
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
    }
}

/// Presents output 1 to a texture it reads back.
@MainActor
@safe private final class OffscreenPresenter: @MainActor PresentationBackend {
    let outputID: UInt64 = 1
    private var device: D3D12Device
    private let texture: GPUTexture
    private let shared: nucleus.skia.DawnSharedTexture
    private var drawing = false

    init(gpu: D3D12RenderGPU) throws {
        guard let native = unsafe gpu.dawn.__d3d12DeviceUnsafe() else {
            throw Unavailable(what: "ID3D12Device")
        }
        var device = unsafe try D3D12Device(
            adopting: native, shaders: [:], uniformBuffers: [:], storageBuffers: [])
        let texture = try device.makeSharedTexture(
            TextureDescriptor(
                "output", width: 64, height: 64, format: .bgra8UnormSrgb, usage: [.renderTarget]))
        unsafe shared = gpu.dawn.importTexture(device.sharedResource(texture.handle))
        guard unsafe shared.isValid() else { throw Unavailable(what: "output texture") }
        // Graphite's turn needs a submission to follow.
        device.beginFrame()
        device.endFrame()
        self.device = device
        self.texture = texture
    }

    func pixels() throws -> [UInt8] { try device.readPixels(texture) }

    func presentableOutputIDs() -> [UInt64] { [outputID] }
    func isReadyToPresent(_ outputID: UInt64) -> Bool { outputID == self.outputID && !drawing }
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}

    func acquireTarget(_ outputID: UInt64) -> D3D12FrameTarget? {
        let read = unsafe device.submittedWork
        guard unsafe shared.beginAccess(.init(fence: read.fence, value: read.value)) else {
            return nil
        }
        drawing = true
        return unsafe D3D12FrameTarget(texture: shared)
    }

    func didSubmitTarget(_ frame: RecordedFrame) -> Bool { endTurn() }
    func present(_ frame: RecordedFrame) -> PresentationAnswer { .accepted }
    func didPresentFrame() {}
    func discardAcquiredTarget(_ outputID: UInt64) { if drawing { _ = endTurn() } }

    private func endTurn() -> Bool {
        drawing = false
        let end = unsafe shared.endAccess()
        for unsafe wait in unsafe end.waits {
            guard (try? unsafe device.wait(for: .init(fence: wait.fence, value: wait.value))) != nil
            else { return false }
        }
        return unsafe end.intact
    }
}
