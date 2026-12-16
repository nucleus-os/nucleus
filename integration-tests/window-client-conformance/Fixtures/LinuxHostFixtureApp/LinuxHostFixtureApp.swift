// An ordinary `@main` application that the Linux host gate launches against a
// test compositor. It reports, once per line on standard output, what a real
// application can observe of its presentation: the frames it was asked to
// draw, its window's configured size, the scale its window renders at, and
// whether its main-actor code runs on the main thread. With
// `NUCLEUS_FIXTURE_SECOND_WINDOW` set it opens a second window, and each line
// names the window it reports. With `NUCLEUS_FIXTURE_WIDE_GAMUT` set its
// marker is Display P3 red, outside sRGB, from frame 40 to frame 100. A
// display headroom above one is reported once per change, as
// `headroom <value> window <name>`.

import Foundation
import Nucleus

@main
struct LinuxHostFixtureApp: App {
    var body: some Scene {
        WindowGroup("Linux host fixture") {
            FixtureRootView(name: "first")
        }
        if ProcessInfo.processInfo.environment["NUCLEUS_FIXTURE_SECOND_WINDOW"] != nil {
            WindowGroup("Linux host fixture second") {
                FixtureRootView(name: "second")
            }
        }
    }
}

@MainActor
final class FixtureRootView: View {
    private let name: String
    private let marker = View()
    private var frames = 0
    private var headroom: Float = 1

    init(name: String) {
        self.name = name
        super.init()
        backgroundColor = Color(0.1, 0.2, 0.3, 1)
        marker.backgroundColor = Color(0.9, 0.5, 0.1, 1)
        addSubview(marker)
        requestFrames { [weak self] time in
            self?.frameDidArrive(at: time)
        }
    }

    override func layout() {
        super.layout()
        marker.frame = Rect(x: 16 + Double(frames % 32), y: 16, width: 64, height: 64)
    }

    private static let showsWideGamut =
        ProcessInfo.processInfo.environment["NUCLEUS_FIXTURE_WIDE_GAMUT"] != nil

    private func frameDidArrive(at time: FrameTime) {
        let callback = DispatchTime.now().uptimeNanoseconds
        frames += 1
        if Self.showsWideGamut {
            marker.backgroundColor =
                (40..<100).contains(frames)
                ? Color(r: 1, g: 0, b: 0, a: 1, in: .displayP3) : Color(0.9, 0.5, 0.1, 1)
        }
        // Moving content keeps frames coming, as an animating app would.
        setNeedsLayout()
        let size = bounds.size
        let scale = window?.surfaceAssociation?.transform.backingScaleFactor.value ?? 0
        let thread = Thread.isMainThread ? "main" : "worker"
        if let current = window?.windowScene?.displayHeadroom.current, current != headroom {
            headroom = current
            FileHandle.standardOutput.write(Data("headroom \(current) window \(name)\n".utf8))
        }
        // Unbuffered, so the harness reads each frame as it happens.
        FileHandle.standardOutput.write(
            Data(
                "frame \(frames) size \(Int(size.width))x\(Int(size.height)) scale \(scale) thread \(thread) window \(name) time \(time.targetPresentationNanoseconds) callback \(callback) interval \(time.refreshIntervalNanoseconds ?? 0)\n"
                    .utf8))
    }
}
