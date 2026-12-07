// An ordinary `@main` application that the Linux host gate launches against a
// test compositor. It reports, once per line on standard output, what a real
// application can observe of its presentation: the frames it was asked to
// draw, its window's configured size, the scale its window renders at, and
// whether its main-actor code runs on the main thread.

import Foundation
import Nucleus

@main
struct LinuxHostFixtureApp: App {
    var body: some Scene {
        WindowGroup("Linux host fixture") {
            FixtureRootView()
        }
    }
}

@MainActor
final class FixtureRootView: View {
    private let marker = View()
    private var frames = 0

    override init() {
        super.init()
        backgroundColor = Color(0.1, 0.2, 0.3, 1)
        marker.backgroundColor = Color(0.9, 0.5, 0.1, 1)
        addSubview(marker)
        requestFrames { [weak self] time in
            self?.frameDidArrive()
        }
    }

    override func layout() {
        super.layout()
        marker.frame = Rect(x: 16 + Double(frames % 32), y: 16, width: 64, height: 64)
    }

    private func frameDidArrive() {
        frames += 1
        // Moving content keeps frames coming, as an animating app would.
        setNeedsLayout()
        let size = bounds.size
        let scale = window?.surfaceAssociation?.transform.backingScaleFactor.value ?? 0
        let thread = Thread.isMainThread ? "main" : "worker"
        // Unbuffered, so the harness reads each frame as it happens.
        FileHandle.standardOutput.write(
            Data(
                "frame \(frames) size \(Int(size.width))x\(Int(size.height)) scale \(scale) thread \(thread)\n"
                    .utf8))
    }
}
