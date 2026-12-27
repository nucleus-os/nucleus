#if os(Windows)
package import FrameExecution
import GPUCore
import GPUD3D12
import NucleusDiagnostics
package import NucleusGraphics
import SkiaGraphiteBridge

/// Presents one window's frames through a DXGI swap chain. Graphite draws
/// each frame to a texture it shares with the window's own queue, which
/// copies it to the swap chain's image. Fences order the two queues, so the
/// CPU waits for neither.
///
/// It belongs to the owner of the core it presents for. Release it before
/// its window goes.
@safe package final class D3D12Presenter: PresentationBackend {
    package let outputID: UInt64
    private let gpu: D3D12RenderGPU
    private let window: UnsafeMutableRawPointer
    private var device: D3D12Device
    private var texture: Texture?
    private var shared: nucleus.skia.DawnSharedTexture?
    private var hasSurface = false
    private var failed = false
    private let log = NucleusLogger(subsystem: "d3d12-presenter")

    /// Graphite's turn on the shared texture.
    private enum Turn { case none, recording, drawn }
    private var turn = Turn.none

    package private(set) var lastExtentWidth: Int32 = 0
    package private(set) var lastExtentHeight: Int32 = 0
    /// Frames show at the refresh after DXGI takes them, so the target
    /// goes unused.
    package var targetPresentationNanoseconds: UInt64?

    private final class Texture {
        let texture: GPUTexture
        init(_ texture: consuming GPUTexture) { self.texture = texture }
    }

    /// Presents to `window`, an `HWND`, once configured.
    package init?(gpu: D3D12RenderGPU, outputID: UInt64, window: UnsafeMutableRawPointer) {
        guard let native = unsafe gpu.dawn.__d3d12DeviceUnsafe() else { return nil }
        do {
            device = unsafe try D3D12Device(
                adopting: native, shaders: [:], uniformBuffers: [:], storageBuffers: [])
        } catch {
            NucleusLogger(subsystem: "d3d12-presenter").error(
                "output \(outputID) has no queue: \(error)")
            return nil
        }
        self.gpu = gpu
        self.outputID = outputID
        unsafe self.window = window
        unsafe shared = nil
    }

    deinit {
        discardAcquiredTarget(outputID)
        unsafe shared?.retire()
        device.releaseSurface()
        texture = nil
        device.waitIdle()
    }

    /// Makes the swap chain and the shared texture `width` × `height`
    /// pixels. The swap chain is opaque.
    package func configure(width: Int32, height: Int32, hasAlpha: Bool) -> Bool {
        precondition(turn == .none, "configure the output between frames")
        let (columns, rows) = (Int(max(1, width)), Int(max(1, height)))
        unsafe shared?.retire()
        unsafe shared = nil
        do {
            if hasSurface {
                try device.resizeSurface(width: columns, height: rows, scale: 1)
            } else {
                try unsafe device.makeSurface(
                    window: window, width: columns, height: rows, scale: 1, generation: 1)
                hasSurface = true
                log.info(
                    "output \(outputID) presents 8-bit sRGB through Direct3D 12 on "
                        + device.adapterName)
            }
            let texture = try device.makeSharedTexture(
                TextureDescriptor(
                    "window", width: columns, height: rows, format: .bgra8UnormSrgb,
                    usage: [.renderTarget]))
            let imported = unsafe gpu.dawn.importTexture(device.sharedResource(texture.handle))
            guard unsafe imported.isValid() else {
                log.error("output \(outputID): Dawn refused the window's texture")
                return false
            }
            self.texture = Texture(texture)
            unsafe shared = imported
        } catch {
            log.error("output \(outputID): \(error)")
            return false
        }
        lastExtentWidth = Int32(columns)
        lastExtentHeight = Int32(rows)
        return true
    }

    // MARK: Frames

    package func presentableOutputIDs() -> [UInt64] {
        unsafe shared == nil ? [] : [outputID]
    }

    package func isReadyToPresent(_ outputID: UInt64) -> Bool {
        unsafe outputID == self.outputID && turn == .none && shared != nil && !failed
            && device.canPresent()
    }

    /// The swap chain presents sRGB whatever its content's range.
    package func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}

    package func acquireTarget(_ outputID: UInt64) -> D3D12FrameTarget? {
        guard isReadyToPresent(outputID), let shared = unsafe shared else { return nil }
        // The last frame's copy reads the texture this one draws to.
        let copied = unsafe device.submittedWork
        guard unsafe shared.beginAccess(.init(fence: copied.fence, value: copied.value)) else {
            log.error("output \(outputID): Graphite's turn did not begin")
            return nil
        }
        turn = .recording
        return unsafe D3D12FrameTarget(texture: shared)
    }

    /// Ends Graphite's turn; the window's queue waits for it on the GPU.
    private func endTurn() -> Bool {
        let end = unsafe shared!.endAccess()
        do {
            for unsafe wait in unsafe end.waits {
                try unsafe device.wait(for: .init(fence: wait.fence, value: wait.value))
            }
        } catch {
            // Without the wait the next copy could read a frame half drawn.
            log.error("output \(outputID): \(error)")
            failed = true
            return false
        }
        return unsafe end.intact
    }

    package func didSubmitTarget(_ frame: RecordedFrame) -> Bool {
        guard frame.outputID == outputID, turn == .recording else { return false }
        turn = .drawn
        return endTurn()
    }

    package func present(_ frame: RecordedFrame) -> PresentationAnswer {
        guard frame.outputID == outputID, turn == .drawn, let texture else { return .refused }
        turn = .none
        guard device.acquireSurface(generation: 1) != nil else { return .refused }
        do {
            try device.presentCopy(of: texture.texture.handle)
        } catch {
            preconditionFailure("the window's texture and swap chain differ: \(error)")
        }
        device.frame { _ in }
        if let loss = device.presentation?.loss {
            log.error("output \(outputID): \(loss)")
            failed = true
            return .refused
        }
        return .accepted
    }

    package func didPresentFrame() {}

    package func discardAcquiredTarget(_ outputID: UInt64) {
        guard outputID == self.outputID else { return }
        if turn == .recording { _ = endTurn() }
        turn = .none
    }
}
#endif
