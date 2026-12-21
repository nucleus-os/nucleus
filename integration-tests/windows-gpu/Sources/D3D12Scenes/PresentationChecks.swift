#if os(Windows)
import GPUCore
import GPUD3D12
import WinSDK

/// GPUD3D12's presentation to a Win32 window: each check opens a window and
/// a device, presents to it as a host would, and returns what it found
/// wrong. Every pixel check compares the image DXGI was given, copied
/// before it was presented, with the geometry it should hold. With
/// `validation`, the debug layer checks every call, and any error it
/// reports fails the check.
package enum PresentationChecks {
    /// The triangle scene presented to a window its size: the presented
    /// image matches the geometry, and every frame reaches DXGI.
    package static func present(_ adapter: D3D12Adapter, validation: Bool) throws -> [String] {
        let window = try Window(width: TriangleScene.size, height: TriangleScene.size)
        var scene = try Scene(adapter, validation: validation)
        try scene.attach(window, generation: 1)
        var failures: [String] = []
        for _ in 0..<5 { _ = scene.triangle(generation: 1) }
        failures += try scene.captureTriangle(generation: 1)
        failures += scene.accounted(frames: 6)
        failures += scene.finish()
        return failures
    }

    /// The window grows and shrinks: the surface follows the host's size,
    /// and each image fills it.
    package static func resize(_ adapter: D3D12Adapter, validation: Bool) throws -> [String] {
        let window = try Window(width: TriangleScene.size, height: TriangleScene.size)
        var scene = try Scene(adapter, validation: validation)
        try scene.attach(window, generation: 1)
        var failures: [String] = []
        _ = scene.triangle(generation: 1)
        for (width, height) in [(96, 48), (40, 72), (TriangleScene.size, TriangleScene.size)] {
            window.resize(width: width, height: height)
            let size = window.clientSize
            guard size == (width, height) else {
                failures.append("the window's client area is \(size), not \(width)×\(height)")
                continue
            }
            try scene.device.resizeSurface(width: width, height: height, scale: 1)
            failures += try scene.captureClear(generation: 1, width: width, height: height)
        }
        failures += try scene.captureTriangle(generation: 1)
        failures += scene.finish()
        return failures
    }

    /// A window with no pixels, as a minimized one reports, and one whose
    /// pixels none show: the surface hands out no image, frames still run,
    /// and presentation resumes once the window shows again.
    package static func hidden(_ adapter: D3D12Adapter, validation: Bool) throws -> [String] {
        let window = try Window(width: TriangleScene.size, height: TriangleScene.size)
        var scene = try Scene(adapter, validation: validation)
        try scene.attach(window, generation: 1)
        var failures: [String] = []
        _ = scene.triangle(generation: 1)
        try scene.device.resizeSurface(width: 0, height: 0, scale: 1)
        for frame in 0..<3 where scene.triangle(generation: 1) {
            failures.append("frame \(frame) acquired an image of a window with no pixels")
        }
        try scene.device.resizeSurface(
            width: TriangleScene.size, height: TriangleScene.size, scale: 1)
        failures += try scene.captureTriangle(generation: 1)

        // Minimized, the window shows nothing; whether DXGI says so is the
        // system's to decide. Once it has, no image is handed out until the
        // window shows again.
        window.minimize()
        var occluded = false
        for _ in 0..<4 {
            let acquired = scene.triangle(generation: 1)
            let now = (scene.device.presentation?.occluded ?? 0) > 0
            if occluded && acquired {
                failures.append("an occluded window's surface handed out an image")
            }
            occluded = now
        }
        window.restore()
        var presented = false
        for _ in 0..<8 where !presented { presented = scene.triangle(generation: 1) }
        if !presented { failures.append("presentation did not resume once the window showed") }
        failures += try scene.captureTriangle(generation: 1)
        failures += scene.finish()
        return failures
    }

    /// Sixty frames in a row: DXGI's latency object signals before each
    /// image is handed out, and DXGI accounts for every frame in order.
    package static func pacing(_ adapter: D3D12Adapter, validation: Bool) throws -> [String] {
        let window = try Window(width: TriangleScene.size, height: TriangleScene.size)
        var scene = try Scene(adapter, validation: validation)
        try scene.attach(window, generation: 1)
        var failures: [String] = []
        var displayed: UInt64 = 0
        for frame in 0..<60 {
            if !scene.triangle(generation: 1) {
                failures.append("frame \(frame) acquired no image")
            }
            let status = scene.device.presentation!
            if let shown = status.displayed {
                if shown < displayed { failures.append("frame \(frame): displayed went back") }
                if shown > status.presented + status.occluded {
                    failures.append("frame \(frame): \(shown) displayed of fewer accepted")
                }
                displayed = shown
            }
        }
        if scene.device.surfaceLateWaits > 0 {
            failures.append("\(scene.device.surfaceLateWaits) waits outlasted the latency object")
        }
        failures += scene.accounted(frames: 60)
        failures += scene.finish()
        return failures
    }

    /// A new generation of the window replaces the surface, the old
    /// generation gets no image, and released surfaces leave the device and
    /// window free to present again.
    package static func teardown(_ adapter: D3D12Adapter, validation: Bool) throws -> [String] {
        var scene = try Scene(adapter, validation: validation)
        var failures: [String] = []
        do {
            let window = try Window(width: TriangleScene.size, height: TriangleScene.size)
            try scene.attach(window, generation: 1)
            _ = scene.triangle(generation: 1)
            try scene.attach(window, generation: 2)
            if scene.triangle(generation: 1) {
                failures.append("a replaced generation acquired an image")
            }
            failures += try scene.captureTriangle(generation: 2)
            scene.device.releaseSurface()
            if scene.device.presentation != nil {
                failures.append("a released surface still reports presentation")
            }
            if scene.triangle(generation: 2) {
                failures.append("a released surface acquired an image")
            }
        }
        // The first window is gone; a second takes a surface of its own.
        let window = try Window(width: TriangleScene.size, height: TriangleScene.size)
        try scene.attach(window, generation: 3)
        failures += try scene.captureTriangle(generation: 3)
        failures += scene.finish()
        return failures
    }

    /// The device is removed while it presents: presentation reports the
    /// loss, hands out no more images, and frames and teardown go on
    /// without blocking.
    package static func loss(_ adapter: D3D12Adapter, validation: Bool) throws -> [String] {
        let window = try Window(width: TriangleScene.size, height: TriangleScene.size)
        var scene = try Scene(adapter, validation: validation)
        try scene.attach(window, generation: 1)
        var failures: [String] = []
        for _ in 0..<3 { _ = scene.triangle(generation: 1) }
        try scene.device.remove()
        for _ in 0..<3 { _ = scene.triangle(generation: 1) }
        if scene.device.presentation?.loss == nil {
            failures.append("presentation reported no loss after the device was removed")
        }
        if scene.triangle(generation: 1) { failures.append("a lost surface acquired an image") }
        scene.device.releaseSurface()
        // Removal makes the debug layer report the removal itself.
        _ = scene.device.validationErrors()
        return failures
    }
}

/// A device that draws the triangle scene to a window's surface.
private struct Scene: ~Copyable {
    var device: D3D12Device
    let pipeline: RenderPipeline
    let color: GPUBuffer
    let arguments: ArgumentTable
    /// The window the surface presents to, kept until the surface goes.
    var window: Window?

    init(_ adapter: D3D12Adapter, validation: Bool) throws {
        var device = try D3D12Device(
            adapter: adapter, shaders: SceneShaders.dxil, uniformBuffers: [0: 16],
            storageBuffers: [], validation: validation)
        let pipeline = try TriangleScene.pipeline(&device)
        let color = try TriangleScene.color(&device)
        arguments = TriangleScene.arguments(color)
        self.pipeline = pipeline
        self.color = color
        self.device = device
    }

    mutating func attach(_ window: Window, generation: UInt64) throws {
        let (width, height) = window.clientSize
        try unsafe device.makeSurface(
            window: UnsafeMutableRawPointer(window.handle), width: width, height: height, scale: 1,
            generation: generation)
        self.window = window
    }

    /// Draws one frame: the triangle when the surface hands out an image
    /// for `generation`. Returns whether it did.
    mutating func triangle(generation: UInt64) -> Bool {
        window?.pump()
        let pipeline = pipeline.handle
        let arguments = arguments
        guard let image = device.acquireSurface(generation: generation) else {
            // Frames run while there is nothing to present.
            device.frame { _ in }
            return false
        }
        return device.frame { frame in
            frame.render(
                "triangle",
                RenderPassDescriptor(
                    width: TriangleScene.size, height: TriangleScene.size,
                    colors: [ColorAttachment(image, load: .clear(TriangleScene.clear))])
            ) { pass in
                pass.draw(pipeline, geometry: arguments, fragment: arguments, vertexCount: 3)
            }
            return true
        }
    }

    /// Presents the triangle once more and compares the image presented.
    mutating func captureTriangle(generation: UInt64) throws -> [String] {
        device.captureNextSurface()
        guard triangle(generation: generation) else { return ["the surface acquired no image"] }
        guard let (width, pixels) = try device.capturedSurface() else {
            return ["no image was captured"]
        }
        guard width == TriangleScene.size, pixels.count == width * width * 4 else {
            return ["the presented image is \(width) pixels wide, not \(TriangleScene.size)"]
        }
        return TriangleScene.compare(pixels, drawn: true).prefix(8).map { "presented: \($0)" }
    }

    /// Presents one frame cleared to red at `width` × `height` and checks
    /// every pixel of the image presented.
    mutating func captureClear(generation: UInt64, width: Int, height: Int) throws -> [String] {
        window?.pump()
        device.captureNextSurface()
        let red = SIMD4<Float>(1, 0, 0, 1)
        guard let image = device.acquireSurface(generation: generation) else {
            return ["the \(width)×\(height) surface acquired no image"]
        }
        let acquired = device.frame { frame in
            frame.render(
                "clear",
                RenderPassDescriptor(
                    width: width, height: height,
                    colors: [ColorAttachment(image, load: .clear(red))])
            ) { _ in }
            return true
        }
        guard acquired else { return ["the \(width)×\(height) surface acquired no image"] }
        guard let (found, pixels) = try device.capturedSurface() else {
            return ["no \(width)×\(height) image was captured"]
        }
        guard found == width, pixels.count == width * height * 4 else {
            return [
                "the presented image is \(found) wide and \(pixels.count / 4) pixels,"
                    + " not \(width)×\(height)"
            ]
        }
        let expected = TriangleScene.bytes(red)
        let wrong = stride(from: 0, to: pixels.count, by: 4).filter {
            Array(pixels[$0..<$0 + 4]) != expected
        }
        guard wrong.isEmpty else {
            return ["\(wrong.count) pixels of the \(width)×\(height) image are not red"]
        }
        return []
    }

    /// Every frame drawn to the surface reached DXGI, which accepted it.
    func accounted(frames: UInt64) -> [String] {
        guard let status = device.presentation else { return ["the device has no surface"] }
        var failures: [String] = []
        if status.submitted != frames {
            failures.append("\(status.submitted) frames submitted, not \(frames)")
        }
        if status.presented + status.occluded != status.submitted {
            failures.append(
                "DXGI accepted \(status.presented + status.occluded) of \(status.submitted) frames")
        }
        if let loss = status.loss { failures.append("presentation was lost: \(loss)") }
        return failures
    }

    /// Releases the surface before its window, and reports what the debug
    /// layer found.
    mutating func finish() -> [String] {
        device.releaseSurface()
        window = nil
        return device.validationErrors().map { "debug layer: \($0)" }
    }
}

/// A top-level popup window that shows nothing of its own. A popup has no
/// caption, so the system imposes no minimum size on it.
@safe private final class Window {
    nonisolated(unsafe) private static var registered = false
    private static let className = Array("NucleusD3D12Check".utf16) + [0]

    let handle: HWND

    init(width: Int, height: Int) throws {
        let instance = unsafe GetModuleHandleW(nil)
        if unsafe !Self.registered {
            var windowClass = unsafe WNDCLASSEXW()
            unsafe windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            unsafe windowClass.lpfnWndProc = { unsafe DefWindowProcW($0, $1, $2, $3) }
            unsafe windowClass.hInstance = instance
            let registered = Self.className.withUnsafeBufferPointer { name in
                unsafe windowClass.lpszClassName = name.baseAddress
                return unsafe RegisterClassExW(&windowClass)
            }
            guard registered != 0 else { throw WindowFailure("RegisterClassExW") }
            unsafe Self.registered = true
        }
        let style = DWORD(WS_POPUP)
        var frame = RECT(left: 0, top: 0, right: LONG(width), bottom: LONG(height))
        unsafe AdjustWindowRect(&frame, style, false)
        let created = Self.className.withUnsafeBufferPointer { name in
            unsafe CreateWindowExW(
                0, name.baseAddress, name.baseAddress, style, 0, 0, frame.right - frame.left,
                frame.bottom - frame.top, nil, nil, instance, nil)
        }
        guard let created = unsafe created else { throw WindowFailure("CreateWindowExW") }
        unsafe handle = created
        unsafe ShowWindow(handle, SW_SHOWNOACTIVATE)
        pump()
        guard clientSize == (width, height) else {
            throw WindowFailure(
                reason: "a \(width)×\(height) window: the system made it \(clientSize)")
        }
    }

    deinit { unsafe DestroyWindow(handle) }

    var clientSize: (Int, Int) {
        var client = RECT()
        unsafe GetClientRect(handle, &client)
        return (Int(client.right - client.left), Int(client.bottom - client.top))
    }

    func resize(width: Int, height: Int) {
        var frame = RECT(left: 0, top: 0, right: LONG(width), bottom: LONG(height))
        unsafe AdjustWindowRect(&frame, DWORD(WS_POPUP), false)
        unsafe SetWindowPos(
            handle, nil, 0, 0, frame.right - frame.left, frame.bottom - frame.top,
            UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE))
        pump()
    }

    func minimize() {
        unsafe ShowWindow(handle, SW_MINIMIZE)
        pump()
    }

    func restore() {
        unsafe ShowWindow(handle, SW_RESTORE)
        pump()
    }

    /// Handles the messages waiting for the thread's windows.
    func pump() {
        var message = unsafe MSG()
        while unsafe PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
            unsafe TranslateMessage(&message)
            unsafe DispatchMessageW(&message)
        }
    }
}

private struct WindowFailure: Error, CustomStringConvertible {
    let description: String
    /// `call` failed, for the thread's last error.
    init(_ call: String) { description = "\(call) failed: \(GetLastError())" }
    init(reason: String) { description = reason }
}
#endif
