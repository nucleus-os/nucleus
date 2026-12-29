import CompositorDrmC
import Glibc
import SessionTestSupport
import Testing
import WaylandTestSupport

/// What a video's codes stand for, as `wp_color_representation_surface_v1`
/// numbers it.
struct VideoEncoding: CustomStringConvertible {
    enum Matrix: UInt32, CaseIterable {
        case bt709 = 2
        case bt601 = 4
        case bt2020 = 6
    }
    enum Range: UInt32, CaseIterable {
        case full = 1
        case limited = 2
    }

    var bits: Int
    var matrix: Matrix
    var range: Range

    static let all = [8, 10].flatMap { bits in
        Matrix.allCases.flatMap { matrix in
            Range.allCases.map { VideoEncoding(bits: bits, matrix: matrix, range: $0) }
        }
    }

    var description: String { "\(bits)-bit \(matrix) \(range)" }

    /// The R'G'B' of a sample, in 10-bit codes.
    func decoded(_ sample: SIMD3<Int>) -> SIMD3<Double> {
        let step = Double(1 << (bits - 8))
        let (black, luma, chroma) =
            range == .full
            ? (0, 256 * step - 1, 256 * step - 1) : (16 * step, 219 * step, 224 * step)
        let y = (Double(sample.x) - black) / luma
        let cb = (Double(sample.y) - 128 * step) / chroma
        let cr = (Double(sample.z) - 128 * step) / chroma
        let (kr, kb) =
            switch matrix {
            case .bt601: (0.299, 0.114)
            case .bt709: (0.2126, 0.0722)
            case .bt2020: (0.2627, 0.0593)
            }
        let red = y + 2 * (1 - kr) * cr
        let blue = y + 2 * (1 - kb) * cb
        return 1023 * SIMD3(red, (y - kr * red - kb * blue) / (1 - kr - kb), blue)
    }

    /// The sample near `color`, in 10-bit codes, that decodes closest to
    /// whole codes, with those codes.
    func sample(near color: SIMD3<Int>) -> (sample: SIMD3<Int>, color: SIMD3<Int>) {
        let limit = 1 << bits
        var center = SIMD3(limit / 4, limit / 2, limit / 2)
        // Each step moves the sample to its best neighbor.
        func distance(_ sample: SIMD3<Int>) -> Double {
            let miss = decoded(sample) - SIMD3<Double>(color)
            return (miss * miss).sum()
        }
        while true {
            var best = center
            for axis in 0..<3 {
                for step in [-1, 1] {
                    var next = center
                    next[axis] += step
                    if distance(next) < distance(best) { best = next }
                }
            }
            if best == center { break }
            center = best
        }
        var found = (miss: Double.infinity, sample: center, color: color)
        for y in -8...8 {
            for cb in -8...8 {
                for cr in -8...8 {
                    let sample = center &+ SIMD3(y, cb, cr)
                    let shown = decoded(sample)
                    let whole = shown.rounded(.toNearestOrEven)
                    let miss = (shown - whole)
                    let worst = max(abs(miss.x), abs(miss.y), abs(miss.z))
                    if worst < found.miss {
                        found = (worst, sample, SIMD3(Int(whole.x), Int(whole.y), Int(whole.z)))
                    }
                }
            }
        }
        return (found.sample, found.color)
    }
}

/// A fullscreen window that fills with one color at a time, from memory the
/// display itself can read, and synchronizes explicitly.
@MainActor
final class VideoWindow {
    static let title = "video"

    private struct Picture {
        let buffer: UInt32
        let memory: OwnedTestFD
    }

    private let peer: WaylandSocketPeer
    private let device: OwnedTestFD
    private let width: Int
    private let height: Int
    private var timeline: UInt32 = 0
    private var point: UInt64 = 0
    private var shown: [Picture] = []
    private var globals: [(name: UInt32, interface: String, version: UInt32)] = []
    private var answered = false
    private var configured = false
    private let registry: UInt32 = 2
    private let sync: UInt32 = 3
    private let compositor: UInt32 = 4
    private let shell: UInt32 = 5
    private let dmabuf: UInt32 = 6
    private let syncManager: UInt32 = 7
    private let colorManager: UInt32 = 8
    private let surface: UInt32 = 9
    private let shellSurface: UInt32 = 10
    private let toplevel: UInt32 = 11
    private let syncSurface: UInt32 = 12
    private let syncTimeline: UInt32 = 13
    private var colorSurface: UInt32?
    private let opaque: UInt32 = 14
    private var nextID: UInt32 = 15

    /// A window of `width` by `height` pixels, on a display of the device
    /// `card` names.
    init(_ session: TestSession, card: String, width: Int, height: Int) throws {
        self.width = width
        self.height = height
        peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
        device = OwnedTestFD(unsafe open(card, O_RDWR | O_CLOEXEC))
        try #require(device.rawValue >= 0, "could not open \(card)")

        var start = WireBuilder()
        start.message(object: 1, opcode: 1) { $0.newId(registry) }
        start.message(object: 1, opcode: 0) { $0.newId(sync) }
        try send(start)
        try serve { answered }

        try #require(unsafe drmSyncobjCreate(device.rawValue, 0, &timeline) == 0)
        var exported: Int32 = -1
        try #require(unsafe drmSyncobjHandleToFD(device.rawValue, timeline, &exported) == 0)
        let timelineFile = OwnedTestFD(exported)

        var setup = WireBuilder()
        for (interface, version, id) in [
            ("wl_compositor", 4, compositor), ("xdg_wm_base", 1, shell),
            ("zwp_linux_dmabuf_v1", 3, dmabuf),
            ("wp_linux_drm_syncobj_manager_v1", 1, syncManager),
            ("wp_color_representation_manager_v1", 1, colorManager),
        ] as [(String, UInt32, UInt32)] {
            let global = try #require(
                globals.first { $0.interface == interface }, "no \(interface)")
            setup.message(object: registry, opcode: 0) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(version)
                $0.newId(id)
            }
        }
        setup.message(object: compositor, opcode: 0) { $0.newId(surface) }
        setup.message(object: shell, opcode: 2) {
            $0.newId(shellSurface)
            $0.object(surface)
        }
        setup.message(object: shellSurface, opcode: 1) { $0.newId(toplevel) }
        setup.message(object: toplevel, opcode: 2) { $0.string(Self.title) }
        setup.message(object: toplevel, opcode: 11) { $0.object(0) }  // set_fullscreen
        setup.message(object: syncManager, opcode: 1) {
            $0.newId(syncSurface)
            $0.object(surface)
        }
        setup.message(object: syncManager, opcode: 2) { $0.newId(syncTimeline) }
        // A color with an alpha channel shows on a plane where it is opaque.
        setup.message(object: compositor, opcode: 1) { $0.newId(opaque) }
        setup.message(object: opaque, opcode: 1) {
            $0.int(0)
            $0.int(0)
            $0.int(Int32(width))
            $0.int(Int32(height))
        }
        setup.message(object: surface, opcode: 4) { $0.object(opaque) }
        setup.message(object: surface, opcode: 6) { _ in }
        try peer.send(setup, fds: timelineFile)
        try serve { configured }
    }

    /// Fill the window with `color`, in 10-bit R'G'B' codes. The compositor
    /// takes R'G'B' in NVIDIA's block-linear layouts alone, which place the
    /// pixels of one color as any other layout does. Its blocks are 128 rows.
    func show(_ color: SIMD3<Int>) throws {
        let pixel = UInt32(3 << 30 | color.z << 20 | color.y << 10 | color.x)
        let rows = (height + 127) / 128 * 128
        try unsafe show(
            format: 0x3033_4241, modifier: 0x0300_0000_0060_6014,  // AB30
            encoding: nil, bitsPerPixel: 32, rows: rows
        ) { bytes, pitch, _ in
            for row in 0..<rows {
                let start = unsafe bytes.baseAddress! + row * pitch
                unsafe start.bindMemory(to: UInt32.self, capacity: width)
                    .update(repeating: pixel, count: width)
            }
        }
    }

    /// Fill the window with one Y'CbCr sample.
    func show(_ sample: SIMD3<Int>, as encoding: VideoEncoding) throws {
        let wide = encoding.bits > 8
        try unsafe show(
            format: wide ? 0x3031_3050 : 0x3231_564E, modifier: 0,  // P010, NV12
            encoding: encoding, bitsPerPixel: wide ? 16 : 8, rows: height * 3 / 2
        ) { bytes, pitch, chroma in
            for row in 0..<(height * 3 / 2) {
                let (even, odd) =
                    row < height ? (sample.x, sample.x) : (sample.y, sample.z)
                let offset = row < height ? row * pitch : chroma + (row - height) * pitch
                let start = unsafe bytes.baseAddress! + offset
                if wide {
                    // Two 10-bit codes at the top of their 16 bits.
                    unsafe start.bindMemory(to: UInt32.self, capacity: width / 2)
                        .update(repeating: UInt32(odd << 22 | even << 6), count: width / 2)
                } else {
                    unsafe start.bindMemory(to: UInt16.self, capacity: width / 2)
                        .update(repeating: UInt16(odd << 8 | even), count: width / 2)
                }
            }
        }
    }

    private func show(
        format: UInt32, modifier: UInt64, encoding: VideoEncoding?, bitsPerPixel: Int,
        rows: Int, fill: (UnsafeMutableRawBufferPointer, _ pitch: Int, _ chroma: Int) -> Void
    ) throws {
        // This NVIDIA fixture imports both video planes into Vulkan before
        // scanout. Each occupies whole 64 KiB pages. Reserve padding for both
        // before learning the pitch, then place chroma after the last luma page.
        let page = 64 * 1024
        let rowBytes = width * bitsPerPixel / 8
        let padding = encoding == nil ? 0 : (2 * page + rowBytes - 1) / rowBytes
        var handle: UInt32 = 0
        var pitch: UInt32 = 0
        var size: UInt64 = 0
        try #require(
            unsafe drmModeCreateDumbBuffer(
                device.rawValue, UInt32(width), UInt32(rows + padding), UInt32(bitsPerPixel),
                0, &handle, &pitch, &size) == 0, "no display memory")
        var descriptor: Int32 = -1
        let exported = unsafe drmPrimeHandleToFD(
            device.rawValue, handle, UInt32(DRM_CLOEXEC | DRM_RDWR), &descriptor)
        _ = drmModeDestroyDumbBuffer(device.rawValue, handle)
        try #require(exported == 0, "could not export display memory")
        let memory = OwnedTestFD(descriptor)
        let mapped = unsafe mmap(
            nil, Int(size), PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
        try #require(unsafe mapped != MAP_FAILED, "could not map display memory")
        let chroma = (height * Int(pitch) + page - 1) / page * page
        unsafe fill(
            UnsafeMutableRawBufferPointer(start: mapped, count: Int(size)), Int(pitch), chroma)
        unsafe munmap(mapped, Int(size))

        let params = nextID
        let picture = Picture(buffer: nextID + 1, memory: memory)
        nextID += 2
        var create = WireBuilder()
        create.message(object: dmabuf, opcode: 1) { $0.newId(params) }
        let offsets = encoding == nil ? [0] : [0, chroma]
        for (plane, offset) in offsets.enumerated() {
            create.message(object: params, opcode: 1) {
                $0.uint(UInt32(plane))
                $0.uint(UInt32(offset))
                $0.uint(pitch)
                $0.uint(UInt32(modifier >> 32))
                $0.uint(UInt32(truncatingIfNeeded: modifier))
            }
        }
        create.message(object: params, opcode: 3) {
            $0.newId(picture.buffer)
            $0.int(Int32(width))
            $0.int(Int32(height))
            $0.uint(format)
            $0.uint(0)
        }
        create.message(object: params, opcode: 0) { _ in }
        if offsets.count == 2 {
            try peer.send(create, fds: memory, memory)
        } else {
            try peer.send(create, fds: memory)
        }
        try answer()

        // The memory is written, so its point is reached before the commit.
        let (acquire, release) = (point + 1, point + 2)
        point = release
        var reached = acquire
        try #require(
            unsafe drmSyncobjTimelineSignal(device.rawValue, &timeline, &reached, 1) == 0)

        var commit = WireBuilder()
        if let colorSurface { commit.message(object: colorSurface, opcode: 0) { _ in } }
        colorSurface = nil
        if let encoding {
            let id = nextID
            nextID += 1
            colorSurface = id
            commit.message(object: colorManager, opcode: 1) {
                $0.newId(id)
                $0.object(surface)
            }
            commit.message(object: id, opcode: 2) {
                $0.uint(encoding.matrix.rawValue)
                $0.uint(encoding.range.rawValue)
            }
        }
        commit.message(object: surface, opcode: 1) {
            $0.object(picture.buffer)
            $0.int(0)
            $0.int(0)
        }
        commit.message(object: surface, opcode: 9) {  // damage_buffer
            $0.int(0)
            $0.int(0)
            $0.int(Int32(width))
            $0.int(Int32(height))
        }
        for (opcode, value) in [(1, acquire), (2, release)] as [(UInt16, UInt64)] {
            commit.message(object: syncSurface, opcode: opcode) {
                $0.object(syncTimeline)
                $0.uint(UInt32(value >> 32))
                $0.uint(UInt32(truncatingIfNeeded: value))
            }
        }
        commit.message(object: surface, opcode: 6) { _ in }
        shown.append(picture)
        // The picture before the last one has left the screen.
        if shown.count > 2 {
            let old = shown.removeFirst()
            commit.message(object: old.buffer, opcode: 0) { _ in }
        }
        try send(commit)
    }

    /// Answer the compositor, and hear any error it sent.
    func answer() throws {
        answered = false
        let id = nextID
        nextID += 1
        var request = WireBuilder()
        request.message(object: 1, opcode: 0) { $0.newId(id) }
        try send(request)
        try serve(callback: id) { answered }
    }

    private func send(_ requests: WireBuilder) throws {
        guard peer.send(requests) else {
            // The compositor said why before it hung up.
            for message in try peer.readAvailable().messages where message.objectId == 1 {
                try handle(message, callback: sync)
            }
            throw TestSessionFailure("Wayland peer send failed")
        }
    }

    private func serve(callback: UInt32? = nil, until done: () -> Bool) throws {
        let end = monotonicNS() + 10_000_000_000
        while !done() {
            let now = monotonicNS()
            guard now < end else { throw TestSessionFailure("the video window had no answer") }
            do {
                try peer.waitReadable(milliseconds: Int32((end - now + 999_999) / 1_000_000))
            } catch {
                throw TestSessionFailure(
                    "\(shown.count) pictures shown, configured \(configured), "
                        + "waiting for \(callback ?? sync): \(error)")
            }
            for message in try peer.readAvailable().messages {
                try handle(message, callback: callback ?? sync)
            }
        }
    }

    private func handle(_ message: WireMessage, callback: UInt32) throws {
        var reply = WireBuilder()
        switch (message.objectId, message.opcode) {
        case (1, 0):
            throw TestSessionFailure(
                "Wayland error \(message.u32(0)).\(message.u32(4)) \(message.string(8) ?? "")")
        case (registry, 0):
            if let global = message.registryGlobal() { globals.append(global) }
        case (callback, 0):
            answered = true
        case (shell, 0):
            reply.message(object: shell, opcode: 3) { $0.uint(message.u32(0)) }
        case (shellSurface, 0):
            reply.message(object: shellSurface, opcode: 4) { $0.uint(message.u32(0)) }
            configured = true
        default: break
        }
        if !reply.bytes.isEmpty { try send(reply) }
    }
}
