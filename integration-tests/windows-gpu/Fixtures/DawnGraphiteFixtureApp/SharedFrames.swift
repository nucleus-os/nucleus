import D3D12Scenes
import GPUCore
import GPUD3D12
import SkiaGraphiteBridge
import WinSDK

/// One frame, two drawers: ``D3D12Device`` draws the triangle scene to a
/// texture on Dawn's `ID3D12Device`, Graphite draws over it through Dawn,
/// and ``D3D12Device`` presents the result. Each has its own queue, and
/// only fences order them.
enum SharedFrames {
    /// Frames presented one after another while the window resizes: every
    /// captured image holds the scene with that frame's overlay over it.
    static func frames() throws -> [String] {
        var pair = try Pair()
        var failures: [String] = []
        var frame = 0
        for (width, height) in [(64, 64), (96, 48), (72, 80), (64, 64)] {
            try pair.resize(width: width, height: height)
            try pair.scene.showWindow()
            for turn in 0..<6 {
                let overlay = Pair.overlays[frame % Pair.overlays.count]
                pair.scene.draw()
                failures += try unsafe pair.overlay(overlay)
                // The frames before it are still on the GPU when the last
                // is captured.
                let image = try pair.scene.present(capturing: turn == 5)
                if turn == 5 {
                    failures += pair.scene.mismatches(image, overlay: overlay).map {
                        "\(width)×\(height): \($0)"
                    }
                }
                frame += 1
            }
        }
        let status = pair.scene.device.presentation!
        if status.submitted != 24 || status.presented + status.occluded != 24 {
            failures.append("\(status.submitted) of 24 frames reached DXGI: \(status)")
        }
        failures += pair.finish()
        return failures
    }

    /// Each drawer's work stays on the GPU until the other's has completed.
    /// A gate holds one side; the side that waits for it must not finish
    /// first, and must finish once the gate opens.
    static func fences() throws -> [String] {
        var pair = try Pair()
        try pair.resize(width: 64, height: 64)
        var failures: [String] = []

        // Direct3D 12 is held, so Graphite waits.
        var gate = unsafe try FenceGate(device: pair.nativeDevice)
        try unsafe pair.scene.device.wait(for: gate.point)
        pair.scene.draw()
        failures += try unsafe pair.overlay(Pair.overlays[0])
        Sleep(200)
        if pair.scene.device.isIdle { failures.append("the gate did not hold Direct3D 12") }
        if unsafe pair.context.pollCompletedSubmissionSerial() >= pair.serial {
            failures.append("Graphite did not wait for Direct3D 12")
        }
        gate.open()
        failures += pair.settle()
        failures += pair.scene.mismatches(
            try pair.scene.readTexture(), overlay: Pair.overlays[0]
        ).map { "Graphite after Direct3D 12: \($0)" }

        // Graphite is held, so Direct3D 12 waits.
        pair.scene.draw()
        pair.scene.device.waitIdle()
        gate = unsafe try FenceGate(device: pair.nativeDevice)
        failures += try unsafe pair.overlay(Pair.overlays[1], after: gate.point)
        pair.scene.draw()
        Sleep(200)
        if unsafe pair.context.pollCompletedSubmissionSerial() >= pair.serial {
            failures.append("the gate did not hold Graphite")
        }
        if pair.scene.device.isIdle {
            failures.append("Direct3D 12 did not wait for Graphite")
        }
        gate.open()
        failures += pair.settle()
        // Direct3D 12 drew last, so nothing of the overlay is left.
        failures += pair.scene.mismatches(try pair.scene.readTexture(), overlay: nil).map {
            "Direct3D 12 after Graphite: \($0)"
        }
        failures += pair.finish()
        return failures
    }

    /// Everything the boundary must refuse, on a device that must survive
    /// it and still draw a correct frame.
    static func refusals() throws -> [String] {
        var pair = try Pair()
        try pair.resize(width: 64, height: 64)
        var failures: [String] = []
        func expect(_ refused: Bool, _ what: String) {
            if !refused { failures.append("\(what) was accepted") }
        }

        unsafe expect(!pair.device.importTexture(nil).isValid(), "no texture")
        // A texture only its own queue may use.
        let exclusive = try pair.scene.device.makeTexture(
            TextureDescriptor(
                "exclusive", width: 8, height: 8, format: .bgra8UnormSrgb, usage: [.renderTarget]))
        unsafe expect(
            pair.scene.device.sharedResource(exclusive.handle) == nil,
            "the resource of an unshared texture")
        do {
            _ = try pair.scene.device.makeSharedTexture(
                TextureDescriptor(
                    "wide", width: 8, height: 8, format: .rgba16Float, usage: [.renderTarget]))
            failures.append("a shared texture of a format that is not BGRA8 was made")
        } catch GPUError.invalidResource {}

        // A recorder of another Dawn device.
        let other = try Pair()
        unsafe expect(
            !other.recorder.wrapSharedSurface(pair.shared!).isValid(),
            "a texture another Dawn device imported")

        // Turns out of order.
        unsafe expect(!pair.shared!.endAccess().intact, "ending a turn that never began")
        pair.scene.draw()
        let after = unsafe pair.scene.device.submittedWork
        unsafe expect(
            !pair.shared!.beginAccess(.init(fence: nil, value: 1)), "a turn after no fence")
        unsafe expect(
            pair.shared!.beginAccess(.init(fence: after.fence, value: after.value)) == true,
            "refusing a turn in order")
        unsafe expect(
            !pair.shared!.beginAccess(.init(fence: after.fence, value: after.value)),
            "a turn within a turn")
        unsafe expect(pair.shared!.endAccess().intact, "refusing to end a turn")

        // The texture of before a resize.
        let stale = unsafe pair.shared!
        let handle = pair.scene.handle
        try pair.resize(width: 64, height: 64)
        pair.scene.draw()
        pair.scene.device.waitIdle()
        pair.scene.device.beginFrame()
        pair.scene.device.endFrame()
        let now = unsafe pair.scene.device.submittedWork
        unsafe expect(
            !stale.beginAccess(.init(fence: now.fence, value: now.value)),
            "a turn on a replaced texture")
        unsafe expect(
            !pair.recorder.wrapSharedSurface(stale).isValid(), "drawing to a replaced texture")
        unsafe expect(
            pair.scene.device.sharedResource(handle) == nil, "the resource of a released texture")

        if unsafe pair.device.isLost() { failures.append("a refusal lost the device") }
        failures += unsafe pair.device.takeErrors().map { "Dawn: \(String($0))" }

        // Drawing outside a turn reaches Dawn, which reports it and drops it.
        let surface = unsafe pair.recorder.wrapSharedSurface(pair.shared!)
        unsafe Pair.paint(surface.getCanvas(), Pair.overlays[0])
        _ = pair.submit()
        unsafe expect(!pair.device.takeErrors().isEmpty, "drawing outside a turn")
        failures += pair.scene.mismatches(try pair.scene.readTexture(), overlay: nil).map {
            "after drawing outside a turn: \($0)"
        }

        pair.scene.draw()
        failures += try unsafe pair.overlay(Pair.overlays[2])
        failures += pair.scene.mismatches(
            try pair.scene.readTexture(), overlay: Pair.overlays[2]
        ).map { "after the refusals: \($0)" }
        failures += pair.finish()
        return failures
    }

    /// A turn that records and then drops its drawing leaves the scene as
    /// it was, and the next frame draws in full.
    static func cancel() throws -> [String] {
        var pair = try Pair()
        try pair.resize(width: 64, height: 64)
        var failures: [String] = []
        for overlay in Pair.overlays {
            pair.scene.draw()
            guard pair.begin() else { return failures + ["the turn did not begin"] }
            let surface = unsafe pair.recorder.wrapSharedSurface(pair.shared!)
            unsafe Pair.paint(surface.getCanvas(), overlay)
            // Graphite inserts a recorder's recordings in order, so the
            // frames after a dropped one take a new recorder.
            _ = unsafe pair.recorder.snapRecording()
            unsafe pair.recorder = pair.context.makeRecorder()
            failures += try pair.end()
            failures += pair.scene.mismatches(try pair.scene.readTexture(), overlay: nil).map {
                "cancelled: \($0)"
            }
            pair.scene.draw()
            failures += try unsafe pair.overlay(overlay)
            failures += pair.scene.mismatches(try pair.scene.readTexture(), overlay: overlay).map {
                "after a cancelled turn: \($0)"
            }
        }
        failures += pair.finish()
        return failures
    }

    /// Dawn's device is lost while Graphite's turn is on the GPU: the turn
    /// ends without its contents, every later one is refused, Direct3D 12
    /// still draws, and a new pair draws a whole frame.
    static func loss() throws -> [String] {
        var failures: [String] = []
        do {
            var pair = try Pair()
            try pair.resize(width: 64, height: 64)
            let gate = unsafe try FenceGate(device: pair.nativeDevice)
            try unsafe pair.scene.device.wait(for: gate.point)
            pair.scene.draw()
            guard pair.begin() else { return ["the turn did not begin"] }
            let surface = unsafe pair.recorder.wrapSharedSurface(pair.shared!)
            unsafe Pair.paint(surface.getCanvas(), Pair.overlays[0])
            guard pair.submit() else { return ["the submission failed"] }
            if unsafe pair.context.pollCompletedSubmissionSerial() >= pair.serial {
                failures.append("the turn was not on the GPU at the loss")
            }
            // Losing the device may wait for its queue, which the gate holds.
            Task.detached {
                Sleep(300)
                gate.open()
            }
            unsafe pair.device.loseDevice()
            if unsafe !pair.context.isDeviceLost() { failures.append("the context is not lost") }
            let end = unsafe pair.shared!.endAccess()
            if unsafe end.intact { failures.append("a lost turn reported its contents intact") }
            for unsafe wait in unsafe end.waits {
                try unsafe pair.scene.device.wait(for: .init(fence: wait.fence, value: wait.value))
            }
            if pair.begin() { failures.append("a turn began on the lost device") }
            if unsafe pair.device.importTexture(
                pair.scene.device.sharedResource(pair.scene.handle)
            ).isValid() {
                failures.append("the lost device imported a texture")
            }
            // The scene covers whatever the lost turn left.
            pair.scene.draw()
            failures += pair.scene.mismatches(try pair.scene.readTexture(), overlay: nil).map {
                "Direct3D 12 after the loss: \($0)"
            }
            pair.scene.finish()
        }
        var pair = try Pair()
        try pair.resize(width: 64, height: 64)
        try pair.scene.showWindow()
        pair.scene.draw()
        failures += try unsafe pair.overlay(Pair.overlays[1])
        failures += pair.scene.mismatches(
            try pair.scene.present(capturing: true), overlay: Pair.overlays[1]
        ).map { "after recovery: \($0)" }
        failures += pair.finish()
        return failures
    }
}

/// One Dawn device with both drawers on it: a generation of the frame.
@safe struct Pair: ~Copyable {
    /// Red, white and black, so no frame passes for the one before it.
    static let overlays = [[0, 0, 255, 255], [255, 255, 255, 255], [0, 0, 0, 255]].map {
        SharedScene.Overlay(solidBytes: $0)
    }

    let device: nucleus.skia.DawnDevice
    let context: nucleus.skia.GraphiteContext
    var recorder: nucleus.skia.Recorder
    var shared: nucleus.skia.DawnSharedTexture?
    var scene: SharedScene
    var serial: UInt64 = 0

    init() throws {
        let device = unsafe nucleus.skia.makeDawnDevice(nil)
        guard let native = unsafe device.__d3d12DeviceUnsafe() else {
            throw GPUError.deviceUnavailable("Dawn opened no D3D12 hardware adapter")
        }
        let context = unsafe nucleus.skia.makeGraphiteDawnContext(device)
        guard unsafe context.isValid() else {
            throw GPUError.deviceUnavailable("Graphite rejected the Dawn device")
        }
        scene = unsafe try SharedScene(adopting: native)
        unsafe recorder = context.makeRecorder()
        unsafe self.context = context
        unsafe self.device = device
        unsafe shared = nil
    }

    var nativeDevice: UnsafeMutableRawPointer { unsafe device.__d3d12DeviceUnsafe()! }

    /// Replaces the shared texture, and with it the generation both sides
    /// draw to.
    mutating func resize(width: Int, height: Int) throws {
        unsafe shared?.retire()
        let imported = unsafe device.importTexture(
            try scene.makeTexture(width: width, height: height))
        guard unsafe imported.isValid() else {
            throw GPUError.deviceUnavailable("Dawn did not import the texture")
        }
        unsafe shared = imported
    }

    func begin() -> Bool {
        let after = unsafe scene.device.submittedWork
        return unsafe shared!.beginAccess(.init(fence: after.fence, value: after.value))
    }

    /// Ends Graphite's turn, and holds Direct3D 12 until it completes.
    mutating func end() throws -> [String] {
        let end = unsafe shared!.endAccess()
        for unsafe wait in unsafe end.waits {
            try unsafe scene.device.wait(for: .init(fence: wait.fence, value: wait.value))
        }
        guard unsafe end.intact else { return ["Graphite's turn lost the texture"] }
        return unsafe end.waits.isEmpty ? ["Graphite's turn ended with nothing to wait for"] : []
    }

    /// One turn of Graphite's: `overlay` over whatever the scene drew,
    /// after `point` or the scene's last frame.
    mutating func overlay(_ overlay: SharedScene.Overlay, after point: D3D12FencePoint? = nil)
        throws -> [String]
    {
        let after = unsafe point ?? scene.device.submittedWork
        guard unsafe shared!.beginAccess(.init(fence: after.fence, value: after.value)) else {
            return ["Graphite's turn did not begin"]
        }
        let surface = unsafe recorder.wrapSharedSurface(shared!)
        guard unsafe surface.isValid() else { return ["Graphite did not wrap the texture"] }
        unsafe Self.paint(surface.getCanvas(), overlay)
        let submitted = submit()
        return try end() + (submitted ? [] : ["Graphite's submission failed"])
    }

    mutating func submit() -> Bool {
        serial += 1
        let recording = unsafe recorder.snapRecording()
        return unsafe recording.isValid() && context.submitAsync(recording, serial).isOk()
    }

    static func paint(_ canvas: nucleus.skia.Canvas, _ overlay: SharedScene.Overlay) {
        func rect(_ area: (x: Range<Int>, y: Range<Int>)) -> nucleus.skia.RectF {
            var rect = nucleus.skia.RectF()
            rect.x = Float(area.x.lowerBound)
            rect.y = Float(area.y.lowerBound)
            rect.width = Float(area.x.count)
            rect.height = Float(area.y.count)
            return rect
        }
        var solid = nucleus.skia.Color()
        solid.b = Float(overlay.solidBytes[0]) / 255
        solid.g = Float(overlay.solidBytes[1]) / 255
        solid.r = Float(overlay.solidBytes[2]) / 255
        solid.a = 1
        var black = nucleus.skia.Color()
        black.a = SharedScene.Overlay.blendedAlpha
        unsafe canvas.drawRect(rect(SharedScene.Overlay.solid), solid)
        unsafe canvas.drawRect(rect(SharedScene.Overlay.blended), black)
    }

    /// Waits for both queues.
    mutating func settle() -> [String] {
        scene.device.waitIdle()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while unsafe context.pollCompletedSubmissionSerial() < serial {
            guard ContinuousClock.now < deadline else { return ["Graphite's work never completed"] }
            Sleep(1)
        }
        return []
    }

    /// Settles both sides, and reports what either found wrong.
    mutating func finish() -> [String] {
        var failures = settle()
        scene.finish()
        failures += unsafe device.takeErrors().map { "Dawn: \(String($0))" }
        if unsafe context.failedSubmissionCallbackCount() != 0 {
            failures.append("a Graphite submission failed")
        }
        if let removal = scene.device.removal { failures.append("\(removal)") }
        return failures
    }
}
