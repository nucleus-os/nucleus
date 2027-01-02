import Foundation
import Glibc
import ControlProtocol
import IPCTransportC
import SessionTestSupport
import Testing
import WaylandTestSupport

/// Process lifetime totals sampled outside the timed loop. Include startup,
/// exclude the shell and helper processes, and keep GPU allocations separate.
@MainActor
func reportCompositorUsage(_ session: TestSession) throws {
    guard TestSession.measures else { return }
    let pid = try #require(session.processID(of: "BitmeadowCompositor"))
    let status = try String(contentsOfFile: "/proc/\(pid)/status", encoding: .utf8)
    let peak = try #require(status.split(separator: "\n").first { $0.hasPrefix("VmHWM:") })
    var clock = clockid_t()
    var time = timespec()
    let found = unsafe clock_getcpuclockid(pid, &clock)
    try #require(found == 0)
    let read = unsafe clock_gettime(clock, &time)
    try #require(read == 0)
    TestSession.report("Compositor cpu_ns=\(time.tv_sec * 1_000_000_000 + time.tv_nsec) \(peak)")
}

func monotonicNS() -> UInt64 {
    var t = timespec()
    precondition(unsafe clock_gettime(CLOCK_MONOTONIC, &t) == 0)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
}

/// One real toplevel over shared memory, or over images the GPU drew. All
/// timing observations come from the public socket, kernel input devices and
/// the session's normal frame counters.
@MainActor
final class DeliveryClient {
    /// Both managers create their per-surface control at object 15.
    enum SurfaceControl: String {
        case alpha = "wp_alpha_modifier_v1"
        case timing = "wp_commit_timing_manager_v1"
    }

    private let control: SurfaceControl?
    private let peer: WaylandSocketPeer
    private var inbox: [WireMessage] = []
    private var image: OwnedTestFD?
    private var gpuImages: GPUDeliveryImages?
    /// Whether each commit from the third on carries a GPU image allocated
    /// for it, in place of the one that turn last used.
    private let freshImages: Bool
    private var capture: OwnedTestFD?
    /// The buffer on the wire. A client of GPU images holds a second one at
    /// the id before it.
    private let imageId: UInt32
    private static let dmabufManager: UInt32 = 14
    private var feedbackId: UInt32 { imageId + 1 }
    private var copyId: UInt32 { imageId + 2 }
    private var frameNumber = 0
    /// GPU images the compositor gave back before the commit that replaces
    /// them, which ``pendingEvents()`` heard and the commit does not wait for.
    private var releasedEarly: Set<UInt32> = []
    /// The frame that last repainted the whole image, and the rows the
    /// newest frame repainted when it repainted fewer.
    private var wholeFrameNumber = 0
    private var band: Range<Int>?
    private(set) var lastPresentation: UInt64 = 0
    private(set) var lastFeedback: (refresh: UInt32, count: UInt64, flags: UInt32)?
    private(set) var lastCommitStart: UInt64 = 0
    private(set) var lastInputStart: UInt64 = 0
    private var width: Int
    private var height: Int
    private var stride: Int { width * 4 }
    private var bytes: Int { stride * height }
    static let title = "Wayland delivery"

    init(
        _ session: TestSession, width: Int, height: Int, verifyPixels: Bool,
        control: SurfaceControl? = nil,
        fill: UInt32? = nil, gpu: Bool = false, freshImages: Bool = false
    )
        throws
    {
        try #require(control == nil || !gpu)
        try #require(gpu || !freshImages)
        self.control = control
        imageId = control != nil ? 17 : gpu ? 16 : 15
        self.freshImages = freshImages
        self.verifyPixels = verifyPixels && TestSession.tier == .kms
        self.width = width
        self.height = height
        peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
        var registry = WireBuilder()
        registry.message(object: 1, opcode: 1) { $0.newId(2) }
        registry.message(object: 1, opcode: 0) { $0.newId(3) }
        try send(registry)
        try deleted(3)
        let globals = inbox.filter { $0.objectId == 2 }.compactMap { $0.registryGlobal() }
        inbox.removeAll()
        var setup = WireBuilder()
        for (index, name) in [
            "wl_compositor", "wl_shm", "xdg_wm_base", "wp_presentation", "wl_seat",
            "zwlr_screencopy_manager_v1", "wl_output",
        ].enumerated() {
            let global = try #require(globals.first { $0.interface == name })
            setup.message(object: 2, opcode: 0) {
                $0.uint(global.name)
                $0.string(name)
                $0.uint(global.version)
                $0.newId(UInt32(index + 3))
            }
        }
        setup.message(object: 3, opcode: 0) { $0.newId(10) }
        setup.message(object: 5, opcode: 2) {
            $0.newId(11)
            $0.object(10)
        }
        setup.message(object: 11, opcode: 1) { $0.newId(12) }
        setup.message(object: 12, opcode: 2) { $0.string(Self.title) }
        setup.message(object: 7, opcode: 1) { $0.newId(13) }
        if let control {
            let manager = try #require(globals.first { $0.interface == control.rawValue })
            setup.message(object: 2, opcode: 0) {
                $0.uint(manager.name)
                $0.string(manager.interface)
                $0.uint(manager.version)
                $0.newId(14)
            }
            setup.message(object: 14, opcode: 1) {
                $0.newId(15)
                $0.object(10)
            }
        }
        setup.message(object: 10, opcode: 6) { _ in }
        try send(setup)
        let clock = try event(6, 0)
        try #require(clock.u32(0) == UInt32(CLOCK_MONOTONIC))
        _ = try event(11, 0)
        if gpu {
            let sharing = try #require(globals.first { $0.interface == "zwp_linux_dmabuf_v1" })
            gpuImages = try shareImages(global: sharing, color: fill ?? Self.oddColor)
        } else {
            image = try makeBuffer(
                pool: imageId - 1, width: width, height: height, stride: stride, format: 1)
        }
        _ = try present(fill: fill)
    }

    /// Draw both GPU images and make a buffer of each. Version 3 of the
    /// protocol lists the layouts the compositor takes as plain events.
    private func shareImages(
        global: (name: UInt32, interface: String, version: UInt32), color: UInt32
    ) throws -> GPUDeliveryImages {
        let manager = Self.dmabufManager
        var bind = WireBuilder()
        bind.message(object: 2, opcode: 0) {
            $0.uint(global.name)
            $0.string(global.interface)
            $0.uint(3)
            $0.newId(manager)
        }
        bind.message(object: 1, opcode: 0) { $0.newId(imageId - 1) }
        try send(bind)
        try deleted(imageId - 1)
        let modifiers = inbox.filter {
            $0.objectId == manager && $0.opcode == 1 && $0.u32(0) == GPUDeliveryImages.format
        }.map { UInt64($0.u32(4)) << 32 | UInt64($0.u32(8)) }
        inbox.removeAll()
        let images = try GPUDeliveryImages(width: width, height: height, modifiers: modifiers)
        // A new id never skips one the client has not used, so each
        // buffer's parameters take the id after it.
        for second in [false, true] {
            images.draw(second: second, color: color)
            try share(images, second: second, params: second ? feedbackId : imageId)
        }
        return images
    }

    /// Make a buffer of the GPU image just drawn, at the id of its turn,
    /// through parameters at the free id `params`.
    private func share(_ images: GPUDeliveryImages, second: Bool, params: UInt32) throws {
        let plane = try images.plane(second: second)
        let buffer = second ? imageId : imageId - 1
        var create = WireBuilder()
        create.message(object: Self.dmabufManager, opcode: 1) { $0.newId(params) }
        create.message(object: params, opcode: 1) {
            $0.uint(0)
            $0.uint(plane.offset)
            $0.uint(plane.stride)
            $0.uint(UInt32(plane.modifier >> 32))
            $0.uint(UInt32(truncatingIfNeeded: plane.modifier))
        }
        create.message(object: params, opcode: 3) {
            $0.newId(buffer)
            $0.int(Int32(width))
            $0.int(Int32(height))
            $0.uint(GPUDeliveryImages.format)
            $0.uint(0)
        }
        create.message(object: params, opcode: 0) { _ in }
        try peer.send(create, fds: plane.file)
        try deleted(params)
    }

    /// Have the window fill its output, which its images are the size of. The
    /// next image it presents shows it so.
    func enterFullscreen() throws {
        var request = WireBuilder()
        request.message(object: 12, opcode: 11) { $0.object(0) }
        try send(request)
        _ = try event(11, 0)
    }

    /// Replace the SHM allocation on the same surface. The preceding
    /// presentation already waited for wl_buffer.release. Both wire IDs
    /// must also come back before the next allocation can use them.
    func replaceImage(width: Int, height: Int, fill: UInt32) throws {
        var destroy = WireBuilder()
        destroy.message(object: imageId, opcode: 0) { _ in }
        destroy.message(object: imageId - 1, opcode: 1) { _ in }
        try send(destroy)
        try deleted(imageId)
        try deleted(imageId - 1)
        self.width = width
        self.height = height
        image = try makeBuffer(
            pool: imageId - 1, width: width, height: height, stride: stride, format: 1)
        _ = try present(fill: fill)
    }

    private func send(_ requests: WireBuilder) throws {
        guard peer.send(requests) else { throw TestSessionFailure("Wayland peer send failed") }
    }

    private func event(
        _ object: UInt32, _ opcode: UInt16,
        matching: (WireMessage) -> Bool = { _ in true }
    ) throws -> WireMessage {
        let end = monotonicNS() + 5_000_000_000
        for _ in 0..<128 {
            if let index = inbox.firstIndex(where: {
                $0.objectId == object && $0.opcode == opcode && matching($0)
            }) {
                return inbox.remove(at: index)
            }
            let time = monotonicNS()
            guard time < end else { break }
            do {
                try peer.waitReadable(milliseconds: Int32((end - time + 999_999) / 1_000_000))
            } catch {
                throw TestSessionFailure(
                    "waiting for \(object).\(opcode), queued \(inbox.map { [$0.objectId, UInt32($0.opcode)] }): \(error)"
                )
            }
            let batch = try peer.readAvailable()
            for message in batch.messages {
                var response = WireBuilder()
                switch (message.objectId, message.opcode) {
                case (1, 0):
                    throw TestSessionFailure(
                        "Wayland error \(message.u32(0)).\(message.u32(4)) \(message.string(8) ?? "")"
                    )
                case (5, 0):
                    response.message(object: 5, opcode: 3) { $0.uint(message.u32(0)) }
                case (11, 0):
                    response.message(object: 11, opcode: 4) { $0.uint(message.u32(0)) }
                case (feedbackId, 2), (copyId, 3):
                    throw TestSessionFailure(
                        "discarded presentation or failed capture on \(message.objectId)")
                default: break
                }
                if !response.bytes.isEmpty { try send(response) }
                if [1, 2, 6, 11, 13, 14, 15, imageId, feedbackId, copyId]
                    .contains(message.objectId)
                {
                    inbox.append(message)
                }
            }
        }
        throw TestSessionFailure("no Wayland event \(object).\(opcode)")
    }

    private func deleted(_ id: UInt32) throws {
        _ = try event(1, 1) { $0.u32(0) == id }
    }

    private func makeBuffer(pool: UInt32, width: Int, height: Int, stride: Int, format: UInt32)
        throws -> OwnedTestFD
    {
        let fd = unsafe bitmeadow_ipc_memfd("bitmeadow-session-delivery")
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        let memory = OwnedTestFD(fd)
        let size = stride * height
        guard ftruncate(fd, off_t(size)) == 0 else {
            throw WaylandWireError.systemCall("ftruncate", errno)
        }
        var create = WireBuilder()
        create.message(object: 4, opcode: 0) {
            $0.newId(pool)
            $0.int(Int32(size))
        }
        create.message(object: pool, opcode: 0) {
            $0.newId(pool + 1)
            $0.int(0)
            $0.int(Int32(width))
            $0.int(Int32(height))
            $0.int(Int32(stride))
            $0.uint(format)
        }
        try peer.send(create, fds: memory)
        return memory
    }

    /// Alternate pixels only for virtual capture verification. Even a
    /// small blue change across a large window flickers on a real display.
    private let verifyPixels: Bool
    static let evenColor: UInt32 = 0xff_30_30_50
    static let oddColor: UInt32 = 0xff_30_30_30
    /// The blue above which a captured pixel shows `evenColor`.
    static let evenBlueThreshold: UInt32 = 0x40

    /// Whether `frame` paints `evenColor`.
    private func isEven(_ frame: Int) -> Bool { verifyPixels && frame.isMultiple(of: 2) }

    /// Repaint the image and commit it, or only `rows` of it, damaging no
    /// more than was repainted.
    func present(
        rows: Range<Int>? = nil, progress: (step: Int, total: Int)? = nil, fill: UInt32? = nil,
        chart: [[UInt32]]? = nil, earliestNs: UInt64? = nil
    ) throws -> UInt64 {
        frameNumber += 1
        let color = fill ?? (isEven(frameNumber) ? Self.evenColor : Self.oddColor)
        let painted = rows ?? 0..<height
        // The compositor releases a shared memory image once it has copied
        // it, and a GPU image once the next one replaces it.
        var buffer = imageId
        var released: UInt32? = imageId
        if let gpuImages {
            try #require(rows == nil && progress == nil && chart == nil)
            let second = frameNumber.isMultiple(of: 2)
            buffer = second ? imageId : imageId - 1
            released = frameNumber == 1 ? nil : second ? imageId - 1 : imageId
            if freshImages && frameNumber > 2 {
                // The last presentation released the buffer this turn used.
                // The feedback's id is free between two presentations.
                var destroy = WireBuilder()
                destroy.message(object: buffer, opcode: 0) { _ in }
                try send(destroy)
                try deleted(buffer)
                try gpuImages.reallocate(second: second)
                gpuImages.draw(second: second, color: color)
                try share(gpuImages, second: second, params: feedbackId)
            } else {
                gpuImages.draw(second: second, color: color)
            }
        } else {
            try paint(painted, color: color, progress: progress, chart: chart)
        }
        if rows == nil { wholeFrameNumber = frameNumber }
        band = rows
        var commit = WireBuilder()
        if let earliestNs {
            try #require(control == .timing)
            commit.message(object: 15, opcode: 0) {
                let seconds = earliestNs / 1_000_000_000
                $0.uint(UInt32(truncatingIfNeeded: seconds >> 32))
                $0.uint(UInt32(truncatingIfNeeded: seconds))
                $0.uint(UInt32(earliestNs % 1_000_000_000))
            }
        }
        commit.message(object: 10, opcode: 1) {
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        commit.message(object: 10, opcode: 2) {
            $0.int(0)
            $0.int(Int32(painted.lowerBound))
            $0.int(Int32(width))
            $0.int(Int32(painted.count))
        }
        commit.message(object: 6, opcode: 1) {
            $0.object(10)
            $0.newId(feedbackId)
        }
        commit.message(object: 10, opcode: 6) { _ in }
        let start = monotonicNS()
        try send(commit)
        lastCommitStart = start
        let feedback = try event(feedbackId, 1)
        let sec = UInt64(feedback.u32(0)) << 32 | UInt64(feedback.u32(4))
        let presented = sec * 1_000_000_000 + UInt64(feedback.u32(8))
        lastFeedback = (
            feedback.u32(12), UInt64(feedback.u32(16)) << 32 | UInt64(feedback.u32(20)),
            feedback.u32(24)
        )
        if let released, releasedEarly.remove(released) == nil { _ = try event(released, 0) }
        try deleted(feedbackId)
        inbox.removeAll()
        try #require(presented >= start)
        lastPresentation = presented
        return presented - start
    }

    /// Write `painted` rows of the shared memory image.
    private func paint(
        _ painted: Range<Int>, color: UInt32, progress: (step: Int, total: Int)?,
        chart: [[UInt32]]?
    ) throws {
        let image = try #require(image)
        var pixels = [UInt32](repeating: color, count: painted.count * width)
        if let chart {
            try #require(!chart.isEmpty && chart.allSatisfy { !$0.isEmpty })
            for y in 0..<painted.count {
                let row = chart[y * chart.count / painted.count]
                for x in 0..<width {
                    pixels[y * width + x] = row[x * row.count / width]
                }
            }
        }
        // Keep the progress strip outside the centered test window. Only
        // one muted segment changes between idle intervals.
        if let progress {
            let segment = width / 2 / progress.total
            for row in 0..<painted.count {
                for step in 0..<progress.total {
                    let start = row * width + width / 4 + segment * step
                    let ink: UInt32 = step < progress.step ? 0xff_78_a5_9c : 0xff_50_50_50
                    for x in 0..<(segment - 4) { pixels[start + x] = ink }
                }
            }
        }
        let written = pixels.withUnsafeBytes {
            unsafe pwrite(
                image.rawValue, $0.baseAddress, $0.count, off_t(painted.lowerBound * stride))
        }
        try #require(written == painted.count * stride)
    }

    func input(_ session: TestSession) throws -> UInt64 {
        let start = monotonicNS()
        lastInputStart = start
        session.keyboard.strike(30)
        _ = try event(13, 3) { $0.u32(8) == 30 && $0.u32(12) == 1 }
        let elapsed = monotonicNS() - start
        _ = try event(13, 3) { $0.u32(8) == 30 && $0.u32(12) == 0 }
        return elapsed
    }

    /// How long the compositor takes to answer a request. The answer uses the
    /// feedback's ID, which is free between two presentations.
    func request() throws -> UInt64 {
        var sync = WireBuilder()
        sync.message(object: 1, opcode: 0) { $0.newId(feedbackId) }
        let start = monotonicNS()
        try send(sync)
        try deleted(feedbackId)
        let elapsed = monotonicNS() - start
        inbox.removeAll()
        return elapsed
    }

    /// The events the compositor sent the client since it last waited for
    /// one: a round trip through the feedback's free ID makes sure every
    /// event sent before it arrived.
    func pendingEvents() throws -> [WireMessage] {
        var sync = WireBuilder()
        sync.message(object: 1, opcode: 0) { $0.newId(feedbackId) }
        try send(sync)
        try deleted(feedbackId)
        defer { inbox.removeAll() }
        if gpuImages != nil {
            for event in inbox where event.opcode == 0 && imageId - 1...imageId ~= event.objectId {
                releasedEarly.insert(event.objectId)
            }
        }
        return inbox.filter { $0.objectId != 1 && $0.objectId != feedbackId }
    }

    /// The wire ID of the buffer the client attached last.
    var attachedBuffer: UInt32 {
        guard gpuImages != nil else { return imageId }
        return frameNumber.isMultiple(of: 2) ? imageId : imageId - 1
    }

    private func prepareCapture(_ frame: ControlRect, fullOutput: Bool) throws
        -> (width: Int, height: Int, stride: Int, start: UInt64)
    {
        var request = WireBuilder()
        request.message(object: 8, opcode: fullOutput ? 0 : 1) {
            $0.newId(copyId)
            $0.int(0)
            $0.object(9)
            if !fullOutput {
                $0.int(Int32(frame.x + frame.width / 2) - 32)
                $0.int(Int32(frame.y + frame.height / 2) - 32)
                $0.int(64)
                $0.int(64)
            }
        }
        let start = monotonicNS()
        try send(request)
        let layout = try event(copyId, 0)
        let format = layout.u32(0)
        let width = Int(layout.u32(4))
        let height = Int(layout.u32(8))
        let stride = Int(layout.u32(12))
        try #require(format == 0 || format == 1)
        try #require(width == (fullOutput ? self.width : 64))
        try #require(height == (fullOutput ? self.height : 64))
        try #require(stride >= width * 4)
        _ = try event(copyId, 6)
        if capture == nil {
            capture = try makeBuffer(
                pool: copyId + 1, width: width, height: height, stride: stride, format: format)
        }
        return (width, height, stride, start)
    }

    func capture(_ frame: ControlRect, fullOutput: Bool) throws -> UInt64 {
        let (width, height, stride, start) = try prepareCapture(frame, fullOutput: fullOutput)
        var copy = WireBuilder()
        copy.message(object: copyId, opcode: 0) { $0.object(copyId + 2) }
        try send(copy)
        _ = try event(copyId, 2)
        let elapsed = monotonicNS() - start
        let memory = try #require(capture)
        /// Whether the captured pixel in `row` holds the color an even frame paints.
        func even(row: Int) throws -> Bool {
            var pixel: UInt32 = 0
            let count = unsafe pread(
                memory.rawValue, &pixel, 4, off_t(row * stride + width / 2 * 4))
            try #require(count == 4)
            return pixel & 255 > Self.evenBlueThreshold
        }
        if let band, fullOutput {
            // Inside the window, clear of its titlebar, the rows that differ
            // from the last whole image are the band the newest frame
            // painted, in one run, and none when it painted the same color.
            let rows =
                max(0, Int(frame.y + 48))..<min(height, Int(frame.y + frame.height - 48))
            let whole = isEven(wholeFrameNumber)
            let changed = try rows.filter { try even(row: $0) != whole }
            if isEven(frameNumber) == whole {
                try #require(changed.isEmpty, "stale from row \(changed.first ?? 0)")
            } else {
                let first = try #require(changed.first)
                let last = try #require(changed.last)
                try #require(last - first + 1 == changed.count, "rows \(first)...\(last) in pieces")
                try #require(
                    (band.count / 2...band.count + 2).contains(changed.count),
                    "\(changed.count) rows changed for a band of \(band.count)")
            }
        } else {
            try #require(try even(row: height / 2) == isEven(frameNumber))
        }
        try destroyCapture()
        return elapsed
    }

    private func destroyCapture() throws {
        var release = WireBuilder()
        release.message(object: copyId, opcode: 1) { _ in }
        release.message(object: 1, opcode: 0) { $0.newId(copyId + 3) }
        try send(release)
        try deleted(copyId)
        try deleted(copyId + 3)
        inbox.removeAll()
    }

    /// The pixels stay constant. Only opacity, reuse and capture vary. The
    /// opacity alternates by enough for a capture to tell only on virtual
    /// displays: on a real one no pixel changes by more than one level.
    func opacityFrame(_ frame: ControlRect, fresh: Bool, captureFrame: Bool, high: Bool)
        async throws -> UInt32?
    {
        try #require(control == .alpha)
        let layout = captureFrame ? try prepareCapture(frame, fullOutput: true) : nil
        var batch = WireBuilder()
        let low: UInt32 = TestSession.tier == .kms ? 0xb0000000 : 0xef000000
        batch.message(object: 15, opcode: 1) { $0.uint(high ? 0xf0000000 : low) }
        if fresh {
            batch.message(object: 10, opcode: 1) {
                $0.object(imageId)
                $0.int(0)
                $0.int(0)
            }
        }
        batch.message(object: 10, opcode: 2) {
            $0.int(0)
            $0.int(0)
            $0.int(Int32(width))
            $0.int(Int32(height))
        }
        batch.message(object: 6, opcode: 1) {
            $0.object(10)
            $0.newId(feedbackId)
        }
        batch.message(object: 10, opcode: 6) { _ in }
        // A new attachment can still be waiting for its SHM copy.
        // Wait for changed content so a capture-only turn cannot win.
        if captureFrame { batch.message(object: copyId, opcode: 2) { $0.object(copyId + 2) } }
        let now = monotonicNS()
        let due = lastPresentation + 35_000_000
        if now < due { try await Task.sleep(for: .nanoseconds(Int64(due - now))) }
        try send(batch)
        let feedback = try event(feedbackId, 1)
        let sec = UInt64(feedback.u32(0)) << 32 | UInt64(feedback.u32(4))
        lastPresentation = sec * 1_000_000_000 + UInt64(feedback.u32(8))
        if fresh { _ = try event(imageId, 0) }
        try deleted(feedbackId)
        guard let layout else { return nil }
        let ready = try event(copyId, 2)
        let seconds = UInt64(ready.u32(0)) << 32 | UInt64(ready.u32(4))
        try #require(seconds * 1_000_000_000 + UInt64(ready.u32(8)) == lastPresentation)
        let memory = try #require(capture)
        var pixel: UInt32 = 0
        let offset = layout.height / 2 * layout.stride + layout.width / 2 * 4
        let count = unsafe pread(memory.rawValue, &pixel, 4, off_t(offset))
        try #require(count == 4)
        try destroyCapture()
        return pixel & 0xffffff
    }
}

/// Leave work outstanding while the foreground client handles input, presents
/// and captures. Reap each batch before issuing the next one.
@MainActor
final class DeliveryPressure {
    private let path: String
    private let writer: WaylandSocketPeer
    private var blocked: WaylandSocketPeer
    private var nextID: UInt32 = 2
    private var delayed: WaylandSocketPeer?
    private let storage: OwnedTestFD
    private var burst = WireBuilder()
    private(set) var blockedReplacements = 0

    init(_ session: TestSession) throws {
        path = session.runtimeDirectory + "/wayland-0"
        writer = try WaylandSocketPeer(path: path)
        blocked = try WaylandSocketPeer(path: path)
        let fd = unsafe bitmeadow_ipc_memfd("bitmeadow-delayed-pool")
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        storage = OwnedTestFD(fd)
        guard ftruncate(fd, 4096) == 0 else {
            throw WaylandWireError.systemCall("ftruncate", errno)
        }
        for id in 2..<1026 {
            burst.message(object: 1, opcode: 0) { $0.newId(UInt32(id)) }
        }
    }

    func begin() throws {
        let client = try WaylandSocketPeer(path: path)
        delayed = client
        var start = WireBuilder()
        start.message(object: 1, opcode: 1) { $0.newId(2) }
        start.message(object: 1, opcode: 0) { $0.newId(3) }
        // Queue the right a full presentation cycle before create_pool.
        try client.send(start, fds: storage)
        var requests = WireBuilder()
        for _ in 0..<1024 {
            requests.message(object: 1, opcode: 0) { $0.newId(nextID) }
            nextID += 1
        }
        if !blocked.send(requests) {
            try #require(blocked.serverClosedConnection())
            blockedReplacements += 1
            blocked = try WaylandSocketPeer(path: path)
            nextID = 2
        }
        try #require(writer.send(burst))
    }

    static func throughDelete(_ id: UInt32, on client: WaylandSocketPeer) throws -> [WireMessage] {
        var events: [WireMessage] = []
        for _ in 0..<128 {
            try client.waitReadable(milliseconds: 1000)
            let batch = try client.readAvailable()
            guard !batch.messages.isEmpty else {
                throw TestSessionFailure("pressure peer disconnected")
            }
            events += batch.messages
            if batch.messages.contains(where: {
                $0.objectId == 1 && $0.opcode == 1 && $0.u32(0) == id
            }) {
                return events
            }
        }
        throw TestSessionFailure("pressure peer missing delete_id")
    }

    func finish() throws {
        let replies = try Self.throughDelete(1025, on: writer)
        try #require(replies.count == 2048)
        let client = try #require(delayed)
        let registry = try Self.throughDelete(3, on: client)
        let shm = try #require(
            registry.filter { $0.objectId == 2 }.compactMap { $0.registryGlobal() }.first {
                $0.interface == "wl_shm"
            })
        var end = WireBuilder()
        end.message(object: 2, opcode: 0) {
            $0.uint(shm.name)
            $0.string("wl_shm")
            $0.uint(1)
            $0.newId(3)
        }
        end.message(object: 3, opcode: 0) {
            $0.newId(4)
            $0.int(4096)
        }
        end.message(object: 4, opcode: 1) { _ in }
        end.message(object: 1, opcode: 0) { $0.newId(5) }
        try #require(client.send(end))
        let results = try Self.throughDelete(5, on: client)
        try #require(results.contains { $0.objectId == 1 && $0.opcode == 1 && $0.u32(0) == 4 })
        delayed = nil
    }
}

extension SessionTests {
    /// A virtual display shows that each commit and key arrives and that
    /// captures hold the newest image. The machine's own display measures
    /// how long they take, with content that does not visibly change.
    @MainActor @Suite
    struct WaylandDeliveryTests {
        /// Keep this connection across each protocol failure. A restarted
        /// server cannot answer the same client's sync and presentation.
        @Test(.kmsTier)
        func aRejectedPeerLeavesTheForegroundClientResponsive() async throws {
            try await TestSession.run { session in
                let client = try DeliveryClient(
                    session, width: 640, height: 360, verifyPixels: true)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                for opcode: UInt16 in [0, 1, .max] {
                    let peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
                    var invalid = WireBuilder()
                    // Missing new_id on sync and get_registry, then unknown opcode.
                    invalid.message(object: 1, opcode: opcode) { _ in }
                    try #require(peer.send(invalid))
                    let deadline = ContinuousClock.now + .seconds(2)
                    while !peer.serverClosedConnection() {
                        try #require(ContinuousClock.now < deadline)
                        try await Task.sleep(for: .milliseconds(1))
                    }
                    _ = try client.input(session)
                    _ = try client.present()
                    _ = try client.capture(window.frame, fullOutput: false)
                }
            }
        }

        @Test(arguments: [false, true])
        func inputPresentationAndCapture(loaded: Bool) async throws {
            try await Self.deliver(loaded: loaded, width: 640, height: 360)
        }

        /// A sparse, maximum-size file forces the full read before the invalid
        /// header is rejected. Reuse IDs only after the peer's sync completes.
        @Test func aProfileReaderCannotHoldForegroundDelivery() async throws {
            try await deliverBesideProfiles(combined: false)
        }

        @Test func combinedClientPressureDuringXwaylandStalls() async throws {
            try await deliverBesideProfiles(combined: true)
        }

        private func deliverBesideProfiles(combined: Bool) async throws {
            try await TestSession.run { session in
                if combined {
                    _ = try Kitty.launch(
                        in: session, title: "x-pressure",
                        options: ["linux_display_server=x11"])
                    _ = try await session.awaitWindow(timeoutSeconds: 30) {
                        $0.title == "x-pressure" && $0.focused && !$0.animating
                    }
                }
                let pressure = combined ? try DeliveryPressure(session) : nil
                let client = try DeliveryClient(
                    session, width: 640, height: 360, verifyPixels: true)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
                var registry = WireBuilder()
                registry.message(object: 1, opcode: 1) { $0.newId(2) }
                registry.message(object: 1, opcode: 0) { $0.newId(3) }
                try #require(peer.send(registry))
                let globals = try DeliveryPressure.throughDelete(3, on: peer)
                let manager = try #require(
                    globals.filter { $0.objectId == 2 }.compactMap { $0.registryGlobal() }.first {
                        $0.interface == "wp_color_manager_v1"
                    })
                var bind = WireBuilder()
                bind.message(object: 2, opcode: 0) {
                    $0.uint(manager.name)
                    $0.string(manager.interface)
                    $0.uint(1)
                    $0.newId(3)
                }
                try #require(peer.send(bind))
                let fd = unsafe bitmeadow_ipc_memfd("profile")
                try #require(fd >= 0)
                let file = OwnedTestFD(fd)
                let size: UInt32 = 32 << 20
                try #require(ftruncate(fd, off_t(size)) == 0)
                var batch = WireBuilder()
                batch.message(object: 3, opcode: 4) { $0.newId(4) }
                batch.message(object: 4, opcode: 1) {
                    $0.uint(0)
                    $0.uint(size)
                }
                batch.message(object: 4, opcode: 0) { $0.newId(5) }
                batch.message(object: 5, opcode: 0) { _ in }
                batch.message(object: 1, opcode: 0) { $0.newId(6) }
                let output = try #require(window.output)
                for pair in 0..<(TestSession.measures ? 10 : 1) {
                    for loaded in [pair.isMultiple(of: 2), !pair.isMultiple(of: 2)] {
                        let server = combined ? session.processID(of: "Xwayland") : nil
                        if combined {
                            try #require(server != nil)
                            if loaded { try session.signal("Xwayland", SIGSTOP) }
                        }
                        defer {
                            if combined && loaded { _ = try? session.signal("Xwayland", SIGCONT) }
                        }
                        let before = try #require(
                            try session.frames().first { $0.output == output })
                        var inputs = [UInt64]()
                        var responses = [UInt64]()
                        let start = monotonicNS()
                        for _ in 0..<25 {
                            if loaded {
                                try pressure?.begin()
                                try peer.send(batch, fds: file)
                            }
                            inputs.append(try client.input(session))
                            _ = try client.present()
                            responses.append(client.lastPresentation - client.lastInputStart)
                            _ = try client.capture(window.frame, fullOutput: false)
                            if loaded {
                                try pressure?.finish()
                                let events = try DeliveryPressure.throughDelete(6, on: peer)
                                try #require(events.contains { $0.objectId == 5 && $0.opcode == 0 })
                            }
                        }
                        let after = try #require(try session.frames().first { $0.output == output })
                        let missed = after.missedDeadlines - before.missedDeadlines
                        if combined { try #require(session.processID(of: "Xwayland") == server) }
                        let label = combined ? "Combined" : "Profile"
                        TestSession.report(
                            "Response \(label) pair=\(pair) loaded=\(loaded) start=\(start) end=\(monotonicNS()) ns=\(responses)"
                        )
                        TestSession.report(
                            "\(label) pair=\(pair) loaded=\(loaded) missed=\(missed) ns=\(inputs)")
                    }
                }
            }
        }

        @Test(.kmsTier, arguments: [800, 3840])
        func fullImage(width: Int) async throws {
            try await Self.deliver(
                width: width, height: width == 800 ? 600 : 2160, fullOutput: true)
        }

        /// The display serves 256 connections. It closes each one past that
        /// at once, the clients it serves keep their input meanwhile, and it
        /// admits a connection again once the others have left.
        @Test(.kmsTier)
        func connectionsPastTheDisplaysLimitAreClosedWhileOthersAreServed() async throws {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("bitmeadow-limit-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }
            /// Whether the display answers `peer`'s sync, or closed it.
            func served(_ peer: WaylandSocketPeer) -> Bool {
                var sync = WireBuilder()
                sync.message(object: 1, opcode: 0) { $0.newId(2) }
                guard peer.send(sync), (try? peer.waitReadable(milliseconds: 2000)) != nil
                else { return false }
                return (try? peer.readAvailable().messages.isEmpty) == false
            }
            try await TestSession.run { session in
                _ = try Kitty.launch(
                    in: session, title: "limit-typed", command: ["sh", "-c", "cat > \(file.path)"])
                _ = try await session.awaitWindow {
                    $0.title == "limit-typed" && $0.focused && !$0.animating
                }
                let path = session.runtimeDirectory + "/wayland-0"
                var peers: [WaylandSocketPeer] = []
                var refused = false
                while !refused, peers.count < 300 {
                    let peer = try WaylandSocketPeer(path: path)
                    if served(peer) { peers.append(peer) } else { refused = true }
                }
                // The shell, the terminal and the session's services hold the rest.
                #expect(
                    refused && (200..<256).contains(peers.count),
                    "the display served \(peers.count) further connections, refused=\(refused)")

                // The letters of "bitmeadow", then Enter.
                for key in [48, 23, 20, 50, 18, 30, 32, 24, 17, 28] as [UInt16] {
                    session.keyboard.strike(key)
                }
                var deadline = Date().addingTimeInterval(10)
                var typed = ""
                while typed != "bitmeadow\n", Date() < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                    typed = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                }
                #expect(
                    typed == "bitmeadow\n",
                    "at the limit kitty's shell read \(typed.debugDescription)")
                #expect(peers.allSatisfy { !$0.serverClosedConnection() })

                peers.removeAll()
                deadline = Date().addingTimeInterval(10)
                var admitted = false
                while !admitted, Date() < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                    admitted = served(try WaylandSocketPeer(path: path))
                }
                #expect(admitted, "no connection was admitted after the others left")
            }
        }

        /// A client that repaints 64 rows of a 3840×2160 image and damages
        /// only those shows them, and nothing else changes.
        @Test(.kmsTier) func changedRows() async throws {
            try await Self.deliver(
                width: 3840, height: 2160, fullOutput: true, content: .rows(1000..<1064))
        }

        /// A client whose images the GPU draws shows each of them.
        @Test(.kmsTier) func gpuImages() async throws {
            try await Self.deliver(width: 3840, height: 2160, fullOutput: true, content: .gpu)
        }

        /// Present one image at a time, each after a key and before a
        /// capture. `phases` instead commits each a further step of the
        /// refresh after the last presentation, so the samples cover every
        /// point a client can commit at, after a key when `keys` is set.
        fileprivate static func deliver(
            loaded: Bool = false, width: Int, height: Int, fullOutput: Bool = false,
            content: DeliveryContent = .image, phases: Bool = false, keys: Bool = false
        )
            async throws
        {
            let band = content.rows
            var gpu = false
            if case .gpu = content { gpu = true }
            let configuration = """
                {"config_version": 1, "outputs": [{"name": "@CONNECTOR-1@",
                 "scale": 1, "mode": {"width": \(width), "height": \(height), "refresh": 60, "custom": true}}]}
                """
            try await TestSession.run(configuration: fullOutput ? configuration : nil) { session in
                if fullOutput {
                    let mode = try #require(try session.outputs().first?.mode)
                    try #require(Int(mode.width) == width && Int(mode.height) == height)
                }
                let client = try DeliveryClient(
                    session, width: width, height: height, verifyPixels: !phases, gpu: gpu)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                try await session.awaitQuiet(output)
                let pressure = loaded ? try DeliveryPressure(session) : nil
                let label =
                    (phases ? (keys ? "keyed-phases-" : "phases-") : loaded ? "pressure-" : "")
                    + (band != nil ? "rows" : gpu ? "gpu" : "image") + "-\(width)x\(height)"
                for _ in 0..<3 {
                    try pressure?.begin()
                    _ = try client.input(session)
                    _ = try client.present(rows: band)
                    if !phases { _ = try client.capture(window.frame, fullOutput: fullOutput) }
                    try pressure?.finish()
                }
                // Event delivery adds work, so measure key, presentation and
                // capture without it.
                let recorder =
                    phases || !TestSession.measures ? TestEventRecorder(session.client) : nil
                try await recorder?.awaitWatching()
                var presentations: [UInt64] = []
                let before = try #require(try session.frames().first { $0.output == output })
                // Starting a session raises the GPU's clocks for the first
                // seconds. Keep committing long enough to sample the clocks
                // the driver settles at.
                let pairs = TestSession.measures ? 20 : 1
                let perSide = 25
                for pair in 0..<pairs {
                    for side in 0..<2 {
                        var samples = [[UInt64]]()
                        var responses: [UInt64] = []
                        var phaseWaits: [UInt64] = []
                        for step in 0..<perSide {
                            if phases {
                                let key = keys ? try client.input(session) : 0
                                let start = monotonicNS()
                                usleep(
                                    useconds_t(
                                        UInt64(step) * before.refreshNanoseconds
                                            / UInt64(perSide) / 1000))
                                let delay = monotonicNS() - start
                                let present = try client.present(rows: band)
                                samples.append([key, present, 0])
                                if keys {
                                    // Keep the phase sweep separate from response time.
                                    // This case verifies feedback without reading pixels.
                                    responses.append(
                                        client.lastPresentation - client.lastInputStart)
                                    phaseWaits.append(delay)
                                }
                                presentations.append(client.lastPresentation)
                                continue
                            }
                            try pressure?.begin()
                            let key = try client.input(session)
                            let present = try client.present(rows: band)
                            // Only one input is outstanding. Its matching
                            // feedback and captured pixels must both pass
                            // before the next sample can start.
                            responses.append(client.lastPresentation - client.lastInputStart)
                            let capture = try client.capture(window.frame, fullOutput: fullOutput)
                            try pressure?.finish()
                            samples.append([key, present, capture])
                            presentations.append(client.lastPresentation)
                        }
                        TestSession.report(
                            "Wayland \(label) pair=\(pair) side=\(side) ns=\(samples)")
                        if !responses.isEmpty {
                            TestSession.report(
                                "Wayland response \(label) input-to-presentation ns=\(responses)")
                        }
                        if !phaseWaits.isEmpty {
                            TestSession.report("Wayland phase wait \(label) ns=\(phaseWaits)")
                        }
                    }
                }
                try reportCompositorUsage(session)
                if let recorder {
                    let last = try #require(presentations.last)
                    _ = try await recorder.awaitEvent {
                        $0.kind == .framePresented && $0.output == output
                            && $0.presentation?.presentationNanoseconds == last
                    }
                    var timings: [UInt64: ControlComposition] = [:]
                    for event in recorder.stop()
                    where event.kind == .framePresented && event.output == output {
                        if let shown = event.presentation, let composition = shown.composition {
                            timings[shown.presentationNanoseconds] = composition
                        }
                    }
                    for stamp in presentations {
                        let frame = try #require(timings[stamp])
                        #expect(frame.armedNanoseconds <= frame.earliestNanoseconds)
                        #expect(frame.earliestNanoseconds <= frame.scheduledNanoseconds)
                        #expect(frame.scheduledNanoseconds <= frame.targetNanoseconds)
                        let selection = [
                            stamp, frame.requestedNanoseconds ?? 0, frame.armedNanoseconds,
                            frame.earliestNanoseconds,
                        ]
                        TestSession.report("Wayland selection ns=\(selection)")
                        let timeline = [
                            frame.scheduledNanoseconds, frame.startNanoseconds,
                            frame.sceneNanoseconds ?? 0, frame.commitNanoseconds ?? 0,
                            frame.readyNanoseconds ?? 0, frame.targetNanoseconds, stamp,
                            frame.compiledPipelines,
                        ]
                        TestSession.report("Wayland composition ns=\(timeline)")
                    }
                }
                if let pressure { #expect(pressure.blockedReplacements > 0) }
                let after = try #require(try session.frames().first { $0.output == output })
                #expect(
                    after.presentedFrames >= before.presentedFrames + UInt64(pairs * 2 * perSide))
                TestSession.report(
                    "Wayland \(label) refresh_ns=\(after.refreshNanoseconds) presented=\(after.presentedFrames - before.presentedFrames) missed=\(after.missedDeadlines - before.missedDeadlines)"
                )
            }
        }

        /// A translucent 4K window blends to the same pixel whether the
        /// compositor holds its image or copies it afresh, and whether the
        /// frame is captured.
        @Test func residentAndFresh4K() async throws {
            let configuration = """
                {"config_version": 1, "outputs": [{"name": "@CONNECTOR-1@",
                 "scale": 1, "mode": {"width": 3840, "height": 2160, "refresh": 60, "custom": true}}]}
                """
            // The machine's own display keeps its mode.
            let virtual = TestSession.tier == .kms
            try await TestSession.run(configuration: virtual ? configuration : nil) { session in
                let mode = try #require(try session.outputs().first?.mode)
                try #require(mode.width == 3840 && mode.height == 2160)
                let client = try DeliveryClient(
                    session, width: 3840, height: 2160, verifyPixels: false, control: .alpha)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                try await session.awaitQuiet(output)
                let orders = [[0, 1, 3, 2], [1, 2, 0, 3], [2, 3, 1, 0], [3, 0, 2, 1]]
                var references: [Bool: UInt32] = [:]
                for block in 0...(TestSession.measures ? 12 : 1) {
                    for mode in orders[block % 4] {
                        var stamps: [UInt64] = []
                        for index in 0..<8 {
                            let high = index.isMultiple(of: 2)
                            if let pixel = try await client.opacityFrame(
                                window.frame, fresh: mode % 2 == 1,
                                captureFrame: mode >= 2, high: high)
                            {
                                if let expected = references[high] {
                                    try #require(pixel == expected)
                                }
                                references[high] = pixel
                            }
                            stamps.append(client.lastPresentation)
                        }
                        TestSession.report("Opacity block=\(block) case=\(mode) flip_ns=\(stamps)")
                    }
                }
                #expect(references.count == 2)
                if virtual { #expect(references[true] != references[false]) }
                try reportCompositorUsage(session)
            }
        }
    }

    /// Physical presentation in the display's own mode.
    @MainActor @Suite(.seatTier)
    struct WaylandSeatTimingTests {
        /// A resident background keeps the output composed. The foreground
        /// connects afresh for each pair and drops its socket to close.
        @Test func windowTransitionsAfterIdle() async throws {
            try await TestSession.run { session in
                let background = try DeliveryClient(
                    session, width: 3840, height: 2160, verifyPixels: false)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                let mode = try #require(try session.outputs().first { $0.id == output }?.mode)
                print("Transition output=\(output.rawValue) mode=\(mode)")
                try await session.awaitQuiet(output)
                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                defer { _ = recorder.stop() }
                let order = [false, true, true, false, false, true]
                var foreground: DeliveryClient?
                for step in 0..<(2 * order.count) {
                    let opening = step.isMultiple(of: 2)
                    let advance = order[step / 2]
                    let transition = try await WindowTransition(
                        step, total: 2 * order.count, advance: advance, session: session,
                        background: background, window: window)
                    if opening {
                        foreground = try DeliveryClient(
                            session, width: 480, height: 300, verifyPixels: false)
                    } else {
                        withExtendedLifetime(foreground) {}
                        foreground = nil
                    }
                    let frames = try await transition.report(
                        opening ? "open" : "close", commit: foreground?.lastCommitStart ?? 0,
                        session: session, recorder: recorder)
                    try #require(frames.count >= 2)
                    if let foreground {
                        #expect(
                            frames.first?.presentationNanoseconds == foreground.lastPresentation)
                    }
                    let others = try session.windows().filter {
                        $0.id != window.id && $0.title == DeliveryClient.title
                    }
                    #expect(others.count == (opening ? 1 : 0))
                }
                try reportCompositorUsage(session)
            }
        }

        /// A client that commits at every point of the refresh, with nothing
        /// else asking for frames: alone, and after a key each time. The
        /// window stays one muted color. Nothing visible changes.
        @Test(arguments: DeliveryContent.phased, [false, true])
        func commitPhasesOnTheOwnDisplay(content: DeliveryContent, keys: Bool) async throws {
            try await WaylandDeliveryTests.deliver(
                width: 3840, height: 2160, content: content, phases: true, keys: keys)
        }
    }
}
