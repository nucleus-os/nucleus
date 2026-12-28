// An ordinary application on the Mac host that goes fullscreen and moves the
// part of a scene that `--scene` names, one step a frame. It rests partway
// until `SIGUSR1` and for good at the end, and prints `scene moves` and
// `scene rests` with the step and the time. With
// `NUCLEUS_FIXTURE_RENDERER=native` set the native renderer draws its window,
// which it says once for each graphics context it draws with. Otherwise
// Graphite does, as in any application.

import Foundation
import MacHost
import MacPresentation
import Nucleus
import NucleusApp
import PaintingMetal
import RendererScenes

struct MacHostFixtureApp: App {
    var body: some Scene {
        WindowGroup("Mac host fixture") {
            MovingScene(part: Launch.part)
        }
    }
}

@main
enum Launch {
    /// The part of the scene that moves.
    fileprivate static let part: MovingScene.Part = {
        let arguments = CommandLine.arguments
        guard let name = arguments.firstIndex(of: "--scene"),
            let value = arguments.dropFirst(name + 1).first,
            let part = MovingScene.Part(rawValue: value)
        else {
            FileHandle.standardError.write(
                Data("usage: MacHostFixtureApp --scene card|all|labels|charts|table\n".utf8))
            exit(2)
        }
        return part
    }()

    @MainActor static func main() {
        // Refuse a wrong argument before anything shows.
        _ = part
        let isNative = ProcessInfo.processInfo.environment["NUCLEUS_FIXTURE_RENDERER"] == "native"
        let composer = WindowComposer { gpu, driver in
            FileHandle.standardOutput.write(Data("native renderer\n".utf8))
            return MetalFrameComposer(gpu, driver)
        }
        NucleusAppRuntime.launch(MacHostFixtureApp.self) {
            MacApplicationAssembly.makeHost(composer: isNative ? composer : nil)
        }
    }
}
