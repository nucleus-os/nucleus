// An ordinary application on the Mac host that goes fullscreen and moves the
// part of a scene that `--scene` names, one step a frame. It rests partway
// until `SIGUSR1` and for good at the end, and prints `scene moves` and
// `scene rests` with the step and the time.

import Foundation
import Nucleus
import RendererScenes

@main
struct MacHostFixtureApp: App {
    /// The part of the scene that moves.
    private let part: String

    init() {
        let arguments = CommandLine.arguments
        guard let name = arguments.firstIndex(of: "--scene"),
            let value = arguments.dropFirst(name + 1).first,
            MovingScene.Part(rawValue: value) != nil
                || MutationWindow.Variant(rawValue: value) != nil
        else {
            // Before anything shows.
            FileHandle.standardError.write(Data("usage: MacHostFixtureApp --scene <part>\n".utf8))
            exit(2)
        }
        self.part = value
    }

    var body: some Scene {
        WindowGroup("Mac host fixture") {
            if let variant = MutationWindow.Variant(rawValue: part) {
                MutationWindow(variant)
            } else {
                MovingScene(part: MovingScene.Part(rawValue: part)!)
            }
        }
    }
}
