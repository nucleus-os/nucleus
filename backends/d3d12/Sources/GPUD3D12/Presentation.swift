#if os(Windows)
public import GPUCore
internal import WinSDK
internal import WinSDK.DirectX.Direct3D12
internal import WinSDK.DirectX._DXGI
internal import WindowsCOM
internal import WindowsGraphics

/// What became of the frames a ``D3D12Device`` drew to its surface. A frame
/// is submitted once its work reaches the queue, accepted once DXGI took it
/// for the window, and displayed once the display showed it; each count
/// includes the next.
public struct D3D12PresentationStatus: Sendable {
    /// Frames whose work reached the queue with the surface's image.
    public var submitted: UInt64 = 0
    /// Frames DXGI accepted for a window that showed.
    public var presented: UInt64 = 0
    /// Frames DXGI accepted while nothing of the window showed. The surface
    /// hands out no image until a test present finds the window showing.
    public var occluded: UInt64 = 0
    /// Frames the display showed, as the swap chain's statistics count
    /// them, or nil while the system reports none.
    public var displayed: UInt64?
    /// Why presentation stopped, once it did. A lost surface hands out no
    /// more images; release it, and the device when it was removed.
    public var loss: GPUError?

    /// No frames yet.
    public init() {}
}

/// A DXGI flip-model swap chain on one Win32 window, bound to the host's
/// generation of that window. Its buffers are BGRA8 written as sRGB, in
/// the sRGB colour space.
@safe final class Surface {
    /// Buffers the swap chain rotates through.
    static let bufferCount: UInt32 = 3
    /// Frames DXGI queues before the latency object holds the next.
    static let latency: UInt32 = 2
    static let flags = UInt32(DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT.rawValue)

    let context: Context
    let window: HWND
    let generation: UInt64
    let swapchain: DXGI.SwapChain4
    let latency: HANDLE
    let handle: TextureHandle
    var width: Int
    var height: Int
    var scale: Double
    var buffers: [Target] = []
    /// The buffer handed out for the open frame.
    var acquired: Int?
    /// The texture the open frame's image is copied from when it ends.
    var source: Target?
    /// DXGI can take the next frame, and no image was handed out for it yet.
    var ready = false
    /// Nothing of the window showed at the last present.
    var hidden = false
    var status = D3D12PresentationStatus()
    /// Copy the next presented image for ``D3D12Device/capturedSurface()``.
    var capture = false
    var readback: Readback?
    /// Waits for the latency object that ran out before it signalled.
    var lateWaits = 0

    init(
        _ context: Context, queue: Queue, window: HWND, width: Int, height: Int, scale: Double,
        generation: UInt64, handle: TextureHandle
    ) throws(GPUError) {
        self.context = context
        unsafe self.window = window
        self.generation = generation
        self.handle = handle
        self.width = width
        self.height = height
        self.scale = scale
        do {
            var iid = DXGI.Factory6.iid
            var created: UnsafeMutableRawPointer? = nil
            try check(unsafe CreateDXGIFactory2(0, &iid, &created))
            let factory = unsafe DXGI.Factory6(owning: created!)
            let desc = DXGI_SWAP_CHAIN_DESC1(
                Width: UInt32(max(width, 1)), Height: UInt32(max(height, 1)),
                Format: DXGI_FORMAT_B8G8R8A8_UNORM, Stereo: false,
                SampleDesc: DXGI_SAMPLE_DESC(Count: 1, Quality: 0),
                // DXGI_USAGE_RENDER_TARGET_OUTPUT
                BufferUsage: 0x20, BufferCount: Self.bufferCount,
                Scaling: DXGI_SCALING_STRETCH, SwapEffect: DXGI_SWAP_EFFECT_FLIP_DISCARD,
                AlphaMode: DXGI_ALPHA_MODE_IGNORE, Flags: Self.flags)
            // DXGI presents through the queue the frames run on.
            let first = unsafe try factory.createSwapChainForHwnd(
                device: queue.commands.raw.assumingMemoryBound(to: IUnknown.self), hWnd: window,
                desc: desc, fullscreenDesc: nil, restrictToOutput: nil)
            // The host owns the window's keys, so Alt+Enter is no
            // fullscreen toggle.
            try unsafe factory.makeWindowAssociation(
                windowHandle: window, flags: UInt32(DXGI_MWA_NO_ALT_ENTER))
            swapchain = try first.query()
            try swapchain.setMaximumFrameLatency(maxLatency: Self.latency)
            var support: UInt32 = 0
            let srgb = DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709
            try unsafe swapchain.checkColorSpaceSupport(
                colorSpace: srgb, colorSpaceSupport: &support)
            guard
                support & UInt32(DXGI_SWAP_CHAIN_COLOR_SPACE_SUPPORT_FLAG_PRESENT.rawValue) != 0
            else { throw GPUError.deviceUnavailable("sRGB presentation") }
            try swapchain.setColorSpace1(colorSpace: srgb)
        } catch let error as GPUError {
            throw error
        } catch {
            throw .deviceUnavailable("DXGI swap chain: \(error)")
        }
        guard let latency = unsafe swapchain.getFrameLatencyWaitableObject() else {
            throw .deviceUnavailable("DXGI frame latency object")
        }
        unsafe self.latency = latency
        if !empty { try takeBuffers() }
    }

    deinit { _ = unsafe CloseHandle(latency) }

    /// Whether the window has no pixels to show.
    var empty: Bool { width == 0 || height == 0 }

    func takeBuffers() throws(GPUError) {
        do {
            for index in 0..<Self.bufferCount {
                let resource: D3D12.Resource = try swapchain.getBuffer(buffer: index)
                buffers.append(
                    try Target(context, presenting: resource, width: width, height: height))
            }
        } catch let error as GPUError {
            throw error
        } catch {
            throw .deviceUnavailable("DXGI swap chain buffers: \(error)")
        }
    }

    /// Drops the surface's references to its buffers. DXGI resizes or
    /// releases a swap chain only once nothing references them, so each
    /// must be the last.
    func dropBuffers() {
        for index in buffers.indices {
            precondition(
                isKnownUniquelyReferenced(&buffers[index]),
                "A swap chain buffer outlived the work that used it")
        }
        buffers.removeAll()
    }

    /// Records a presentation failure, and the removal behind it.
    func lose(_ error: WindowsError, queue: Queue) {
        queue.noteRemoval()
        let removed = queue.removal.map { WindowsError($0) }
        status.loss = .deviceUnavailable(
            "DXGI presentation: \(error)" + (removed.map { ", device removed: \($0)" } ?? ""))
    }

    func present(queue: Queue) {
        status.submitted += 1
        guard status.loss == nil else { return }
        if let removal = queue.removal {
            lose(WindowsError(removal), queue: queue)
            return
        }
        do {
            // One vertical blank: frames reach the window at its refresh.
            let answer = try swapchain.present(syncInterval: 1, flags: 0)
            hidden = answer == DXGI_STATUS_OCCLUDED
            if hidden { status.occluded += 1 } else { status.presented += 1 }
        } catch {
            lose(error, queue: queue)
            return
        }
        var statistics = DXGI_FRAME_STATISTICS()
        if (try? unsafe swapchain.getFrameStatistics(stats: &statistics)) != nil {
            status.displayed = UInt64(statistics.PresentCount)
        }
    }

    /// Whether the window shows again, which a present that only tests
    /// finds out.
    func showing(queue: Queue) -> Bool {
        guard hidden else { return true }
        do {
            let answer = try swapchain.present(
                syncInterval: 0, flags: UInt32(DXGI_PRESENT_TEST))
            hidden = answer == DXGI_STATUS_OCCLUDED
        } catch {
            lose(error, queue: queue)
            return false
        }
        return !hidden
    }
}

extension D3D12Device {
    /// Presents frames to `window`, an `HWND`, which is `width` × `height`
    /// pixels at `scale` pixels per point. The surface belongs to the
    /// host's `generation` of the window and replaces any earlier surface,
    /// once the work that used it has completed. Release it before the
    /// window goes.
    public mutating func makeSurface(
        window: UnsafeMutableRawPointer, width: Int, height: Int, scale: Double,
        generation: UInt64
    ) throws(GPUError) {
        precondition(!queue.recording, "make the surface between frames")
        precondition(width >= 0 && height >= 0 && scale > 0)
        releaseSurface()
        if let removal { throw removal }
        let reserved: TextureHandle = register()
        surface = unsafe try Surface(
            context, queue: queue, window: window.assumingMemoryBound(to: HWND__.self),
            width: width, height: height,
            scale: scale, generation: generation, handle: reserved)
    }

    /// Releases the surface once the work that used it has completed.
    public mutating func releaseSurface() {
        guard let surface else { return }
        precondition(!queue.recording, "release the surface between frames")
        waitIdle()
        surface.dropBuffers()
        self.surface = nil
    }

    /// The image for the next frame to draw to, or nil when there is none
    /// to draw: the surface belongs to another `generation` of the window,
    /// the window has no pixels or none show, or the surface was lost. It
    /// first waits until DXGI can take another frame. Call it between
    /// frames; the next frame presents the image when it ends.
    public mutating func acquireSurface(generation: UInt64) -> TextureHandle? {
        precondition(!queue.recording, "acquire the surface between frames")
        guard let surface, surface.generation == generation, surface.acquired == nil,
            surface.status.loss == nil, !surface.empty, surface.showing(queue: queue)
        else { return nil }
        waitForSurface()
        surface.ready = false
        let index = Int(surface.swapchain.getCurrentBackBufferIndex())
        surface.acquired = index
        targets[surface.handle] = surface.buffers[index]
        return surface.handle
    }

    /// Whether a frame begun now is presented without a wait: something of
    /// the window shows and DXGI can take the frame.
    package mutating func canPresent() -> Bool {
        guard let surface, surface.status.loss == nil, removal == nil, !surface.empty,
            surface.showing(queue: queue)
        else { return false }
        if !surface.ready {
            surface.ready =
                unsafe WaitForSingleObjectEx(surface.latency, 0, true) == WAIT_OBJECT_0
        }
        return surface.ready
    }

    /// Waits until DXGI can take another frame. A frame drawn over several
    /// submissions waits here before the first and acquires its image
    /// before the last; acquiring then waits no more.
    package mutating func waitForSurface() {
        guard let surface, !surface.ready else { return }
        // The object signals once DXGI holds fewer than its latency of
        // frames; a second without it means the display stopped taking
        // them, and the frame goes ahead.
        if unsafe WaitForSingleObjectEx(surface.latency, 1000, true) != WAIT_OBJECT_0 {
            surface.lateWaits += 1
        }
        surface.ready = true
    }

    /// Resizes the surface to `width` × `height` pixels at `scale` pixels
    /// per point, once the work that used its images has completed. A
    /// window with no pixels keeps its surface and draws nothing.
    public mutating func resizeSurface(width: Int, height: Int, scale: Double) throws(GPUError) {
        precondition(!queue.recording, "resize the surface between frames")
        precondition(width >= 0 && height >= 0 && scale > 0)
        guard let surface else { return }
        surface.scale = scale
        guard width != surface.width || height != surface.height else { return }
        waitIdle()
        surface.dropBuffers()
        surface.width = width
        surface.height = height
        guard !surface.empty, surface.status.loss == nil else { return }
        do {
            try surface.swapchain.resizeBuffers(
                bufferCount: 0, width: UInt32(width), height: UInt32(height),
                newFormat: DXGI_FORMAT_UNKNOWN, swapChainFlags: Surface.flags)
        } catch {
            surface.lose(error, queue: queue)
            throw surface.status.loss!
        }
        try surface.takeBuffers()
    }

    /// Fills the acquired image from `texture`, a shared texture the
    /// surface's size, when the next frame ends: after what that frame
    /// draws to the texture, and in place of anything it draws to the image.
    package mutating func presentCopy(of texture: TextureHandle) throws(GPUError) {
        precondition(!queue.recording, "choose the copy between frames")
        guard let surface, surface.acquired != nil, let source = targets[texture], source.shared,
            source.width == surface.width, source.height == surface.height
        else { throw .invalidResource }
        surface.source = source
    }

    /// The surface's size in pixels, its pixels per point, and the host
    /// generation it belongs to, or nil without one.
    public var surfaceGeometry: (width: Int, height: Int, scale: Double, generation: UInt64)? {
        surface.map { ($0.width, $0.height, $0.scale, $0.generation) }
    }

    /// The format the surface's images are drawn in.
    public var surfaceFormat: TextureFormat { .bgra8UnormSrgb }

    /// What became of the frames drawn to the surface, or nil without one.
    public var presentation: D3D12PresentationStatus? { surface?.status }

    /// Waits for the latency object that ran out before it signalled.
    package var surfaceLateWaits: Int { surface?.lateWaits ?? 0 }

    /// Copies the next presented image, for ``capturedSurface()``.
    package mutating func captureNextSurface() { surface?.capture = true }

    /// The image the capture copied, rows top first, once its frame has
    /// completed; nil when no frame presented since the capture began.
    package mutating func capturedSurface() throws(GPUError) -> (width: Int, pixels: [UInt8])? {
        guard let readback = surface?.readback else { return nil }
        waitIdle()
        surface?.readback = nil
        if let removal { throw removal }
        return (readback.width, try readback.pixels())
    }

    /// Ends the open frame: moves an acquired image to the present state,
    /// submits the frame and presents the image.
    mutating func finishFrame() {
        timer?.record(1, queue)
        guard let surface, let index = surface.acquired else {
            timer?.record(2, queue)
            queue.submit()
            return
        }
        let buffer = surface.buffers[index]
        queue.use(buffer)
        if let source = surface.source {
            queue.use(source)
            queue.transition(source, to: D3D12_RESOURCE_STATE_COPY_SOURCE)
            queue.transition(buffer, to: D3D12_RESOURCE_STATE_COPY_DEST)
            queue.record { list in
                list.copyResource(dstResource: buffer.resource, srcResource: source.resource)
            }
            surface.source = nil
        }
        if surface.capture {
            surface.readback = try? Readback(buffer, queue: queue)
            surface.capture = false
        }
        timer?.record(2, queue)
        queue.transition(buffer, to: D3D12_RESOURCE_STATE_PRESENT)
        queue.submit { surface.present(queue: queue) }
        targets[surface.handle] = nil
        surface.acquired = nil
    }
}
#endif
