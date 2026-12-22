import D3D12Scenes
import GPUCore
import GPUD3D12
import SkiaGraphiteBridge
import WinSDK
import ucrt

/// What sharing a frame costs, measured on the display the GPU drives. Four
/// kinds of frame take turns in short blocks, so whatever else the machine
/// does falls on each alike, and all show one unchanging dark grey.
enum SharedTiming {
    enum Kind: String, CaseIterable {
        /// Direct3D 12 draws to the surface's image.
        case direct
        /// Direct3D 12 draws to the shared texture and copies it.
        case copied
        /// Graphite takes a turn between the two.
        case shared
        /// The shared frame, held until all of it is submitted, so the GPU
        /// never waits for the CPU within it.
        case queued
    }

    static let size = (width: 2560, height: 1440)
    static let block = 110
    /// Frames at the start of a block, which follow another kind.
    static let settling = 10

    /// One frame's costs, in microseconds.
    struct Sample {
        var interval: Double
        var cpu: Double
        var turn: Double
        /// The measured frames it drew: the drawing, and the copy.
        var first: Int
        var last: Int
    }

    /// Runs each kind for `rounds` blocks and prints what its frames cost.
    static func measure(rounds: Int) throws -> [String] {
        var pair = try Pair()
        try pair.resize(width: size.width, height: size.height)
        try pair.scene.showWindow()
        // Linear light; Graphite's colour is the same grey, encoded.
        let grey = SIMD4<Float>(0.0144, 0.0144, 0.0144, 1)
        var failures: [String] = []
        var samples: [Kind: [Sample]] = [:]
        var frames = 0
        var last = now()

        func draw(_ kind: Kind, _ pair: inout Pair) throws -> Sample {
            pair.scene.device.waitForSurface()
            let start = now()
            let interval = start - last
            last = start
            var turn = 0.0
            let first = frames
            if kind == .direct {
                try pair.scene.presentDirectly(grey)
                frames += 1
            } else {
                var gate: FenceGate?
                if kind == .queued {
                    let made = unsafe try FenceGate(device: pair.nativeDevice)
                    try unsafe pair.scene.device.wait(for: made.point)
                    gate = made
                }
                pair.scene.clear(grey)
                if kind != .copied {
                    let begun = now()
                    guard pair.begin() else { throw GPUError.invalidResource }
                    let surface = unsafe pair.recorder.wrapSharedSurface(pair.shared!)
                    unsafe paint(surface.getCanvas())
                    if !pair.submit() { failures.append("Graphite's submission failed") }
                    failures += try pair.end()
                    turn = now() - begun
                }
                _ = try pair.scene.present(capturing: false)
                gate?.open()
                frames += 2
            }
            return Sample(
                interval: interval, cpu: now() - start, turn: turn, first: first, last: frames - 1)
        }

        // Pipelines and allocations settle first.
        for _ in 0..<60 { _ = try draw(.shared, &pair) }
        frames = 0
        try pair.scene.device.measureFrames(rounds * block * 7)
        for round in 0..<rounds {
            // Each kind leads some rounds.
            for offset in Kind.allCases.indices {
                let kind = Kind.allCases[(round + offset) % Kind.allCases.count]
                let begun = now()
                defer {
                    let milliseconds = Int((now() - begun) / 1000)
                    print("round \(round) \(kind.rawValue): \(milliseconds) ms")
                    _ = fflush(nil)
                }
                for frame in 0..<block {
                    let sample = try draw(kind, &pair)
                    if frame >= settling { samples[kind, default: []].append(sample) }
                }
            }
        }
        let measured = try pair.scene.device.measuredFrames()
        guard measured.frames.count == frames else {
            return ["\(measured.frames.count) of \(frames) frames were measured"]
        }
        let scale = 1_000_000 / Double(measured.ticksPerSecond)
        func gpu(_ from: UInt64, _ to: UInt64) -> Double { Double(Int64(to) - Int64(from)) * scale }

        print("\(pair.scene.device.adapterName), \(size.width)×\(size.height), microseconds")
        print("kind measure median p95 p99 max")
        for kind in Kind.allCases {
            let samples = samples[kind]!
            func report(_ name: String, _ value: (Sample) -> Double) {
                let values = samples.map(value).sorted()
                func at(_ share: Double) -> String {
                    let tenths = Int((values[Int(Double(values.count - 1) * share)] * 10).rounded())
                    return "\(tenths / 10).\(abs(tenths % 10))"
                }
                print(kind.rawValue, name, at(0.5), at(0.95), at(0.99), at(1))
            }
            report("frame-interval") { $0.interval }
            report("cpu-frame") { $0.cpu }
            report("gpu-draw") {
                gpu(measured.frames[$0.first].start, measured.frames[$0.first].drawn)
            }
            if kind != .direct {
                report("gpu-between") {
                    gpu(measured.frames[$0.first].drawn, measured.frames[$0.last].start)
                }
                report("gpu-copy") {
                    gpu(measured.frames[$0.last].drawn, measured.frames[$0.last].end)
                }
            }
            if kind == .shared || kind == .queued { report("cpu-turn") { $0.turn } }
            report("gpu-frame") {
                gpu(measured.frames[$0.first].start, measured.frames[$0.last].end)
            }
            let median = samples.map(\.interval).sorted()[samples.count / 2]
            let late = samples.count(where: { $0.interval > median * 1.5 })
            print(kind.rawValue, "late-frames", late, "of", samples.count)
        }
        let status = pair.scene.device.presentation!
        print(
            "presented \(status.presented), occluded \(status.occluded), "
                + "late waits \(pair.scene.device.surfaceLateWaits)")
        if status.occluded != 0 { failures.append("the window was hidden for some frames") }
        failures += pair.finish()
        return failures
    }

    /// A panel of rectangles in the scene's own grey.
    static func paint(_ canvas: nucleus.skia.Canvas) {
        var grey = nucleus.skia.Color()
        grey.r = 0.125
        grey.g = 0.125
        grey.b = 0.125
        grey.a = 1
        for index in 0..<40 {
            var rect = nucleus.skia.RectF()
            rect.x = Float(100 + index % 8 * 220)
            rect.y = Float(100 + index / 8 * 160)
            rect.width = 200
            rect.height = 140
            unsafe canvas.drawRect(rect, grey)
        }
    }

    /// Microseconds of the performance counter.
    static func now() -> Double {
        var count = LARGE_INTEGER()
        var frequency = LARGE_INTEGER()
        unsafe QueryPerformanceCounter(&count)
        unsafe QueryPerformanceFrequency(&frequency)
        return unsafe Double(count.QuadPart) * 1_000_000 / Double(frequency.QuadPart)
    }
}
