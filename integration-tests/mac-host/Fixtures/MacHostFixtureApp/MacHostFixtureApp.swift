// An ordinary application on the Mac host that goes fullscreen and moves the
// part of a scene that `--scene` names, one step a frame. It rests partway
// until `SIGUSR1` and for good at the end, and prints `scene moves` and
// `scene rests` with the step and the time.

import Foundation
import Bitmeadow
import RendererScenes

@main
@MainActor
enum MacHostFixtureApp {
    static func main() {
        // Launch Services starts the app without the test's standard streams.
        if let path = ProcessInfo.processInfo.environment["BITMEADOW_SCENE_REPORT"] {
            guard let log = FileHandle(forWritingAtPath: path),
                dup2(log.fileDescriptor, STDOUT_FILENO) >= 0,
                dup2(log.fileDescriptor, STDERR_FILENO) >= 0
            else { exit(3) }
        }
        if CommandLine.arguments.contains("transition-control") {
            WindowTransition.start()
            DisplayControl.run([])
        } else if CommandLine.arguments.contains("metal-delay") {
            DisplayControl.run(
                [0.0, 0.0, 0.003, 0.0015, 0.0, 0.003].map {
                    .init(rest: 2, frames: 90, drawAfter: $0)
                })
        } else if CommandLine.arguments.contains("metal-resume") {
            DisplayControl.run([
                .init(rest: 2, frames: 90, drawAfter: 0.0015),
                .init(rest: 0.05, frames: 1), .init(rest: 0.5, frames: 1),
                .init(rest: 2, frames: 1), .init(rest: 0.05, frames: 12),
                .init(rest: 2, frames: 12),
            ])
        } else {
            if CommandLine.arguments.contains(where: WindowTransition.scenes.contains) {
                WindowTransition.start()
            }
            SceneFixture.main()
        }
    }
}

private struct SceneFixture: App {
    private let part: String

    init() {
        let arguments = CommandLine.arguments
        guard let name = arguments.firstIndex(of: "--scene"),
            let value = arguments.dropFirst(name + 1).first,
            MovingScene.Part(rawValue: value) != nil
                || MutationWindow.Variant(rawValue: value) != nil
                || WindowTransition.scenes.contains(value)
        else {
            // Before anything shows.
            FileHandle.standardError.write(Data("usage: MacHostFixtureApp --scene <part>\n".utf8))
            exit(2)
        }
        self.part = value
    }

    var body: some Scene {
        WindowGroup("Mac host fixture") {
            if WindowTransition.scenes.contains(part) {
                TransitionView(dense: part == "dense-resize" || part == "resize-cost")
            } else if let variant = MutationWindow.Variant(rawValue: part) {
                MutationWindow(variant)
            } else {
                MovingScene(part: MovingScene.Part(rawValue: part)!)
            }
        }
    }
}

@MainActor
final class TransitionView: View {
    static weak var current: TransitionView?
    private(set) var layouts = 0
    var observeLayout: ((Double, Double) -> Void)?
    let marker = View()
    private let corners = (0..<4).map { _ in View() }
    private let label = Label()

    private let table: View?

    init(dense: Bool) {
        table = dense ? MovingScene.stationaryTable() : nil
        super.init()
        Self.current = self
        if let table { addSubview(table) }
        backgroundColor = Color(0.13, 0.17, 0.21, 1)
        label.textColor = Color(0.66, 0.68, 0.70, 1)
        addSubview(label)
        marker.backgroundColor = Color(0.32, 0.43, 0.5, 1)
        addSubview(marker)
        for corner in corners {
            corner.backgroundColor = Color(0.24, 0.39, 0.46, 1)
            addSubview(corner)
        }
    }

    override func layout() {
        layouts += 1
        let w = bounds.width, h = bounds.height
        table?.frame = bounds
        observeLayout?(w, h)
        for (i, corner) in corners.enumerated() {
            if table != nil {
                // Only an intermediate layout paints violet. Scaling either
                // endpoint cannot satisfy the capture check.
                corner.backgroundColor =
                    w > 800 && w < 960
                    ? Color(0.43, 0.30, 0.46, 1) : Color(0.24, 0.39, 0.46, 1)
            }
            corner.frame = Rect(
                x: i % 2 == 0 ? 0 : w - 64, y: i < 2 ? 0 : h - 64, width: 64, height: 64)
        }
        label.frame = Rect(x: w / 2 - 100, y: h / 2 - 16, width: 200, height: 32)
        label.text = "Bitmeadow  \(Int(w)) × \(Int(h))  #\(layouts)"
    }

    func matchesRegions(width: Double, height: Double, top: Double) -> Bool {
        guard let scene = window?.windowScene, matches(width: width, height: height),
            scene.insets.safeArea.top == top
        else { return false }
        let regions = scene.insets.additionalSafeAreas
        if top == 0 { return regions.isEmpty && scene.insets.displayExclusions.isEmpty }
        guard regions.count == 2, scene.insets.displayExclusions.count == 1 else { return false }
        let y = top / 2
        let left = Point(x: 32, y: y)
        let right = Point(x: width - 32, y: y)
        let center = Point(x: width / 2, y: y)
        return regions[0].contains(left) && regions[1].contains(right)
            && scene.hitTest(at: left)?.view === corners[0]
            && scene.hitTest(at: right)?.view === corners[1]
            && scene.insets.displayExclusions[0].contains(center)
            && scene.hitTest(at: center) == nil
    }

    func matches(width: Double, height: Double) -> Bool {
        bounds.width == width && bounds.height == height
            && corners.enumerated().allSatisfy { i, view in
                hitTest(Point(x: i % 2 == 0 ? 32 : width - 32, y: i < 2 ? 32 : height - 32))
                    === view
            }
    }
}
