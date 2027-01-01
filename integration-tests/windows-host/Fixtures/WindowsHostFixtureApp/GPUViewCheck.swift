import GPUViewScenes
import Bitmeadow
import BitmeadowGPUView

/// A view the application draws once on each device it gets.
@MainActor
final class GPUViewCheck {
    static var isRequested: Bool { CommandLine.arguments.contains("--gpu-view-check") }

    let view = GPUView(shaders: FillRenderer.shaders) { try FillRenderer(device: &$0) }
    private var submissions = 0
    private var restingFrames = 0

    init() {
        // Near the background's brightness, as everything here is.
        view.update = { _ in
            GPUViewUpdate(
                FillRenderer.Content(color: SIMD4(0.03, 0.05, 0.09, 1)), continues: false)
        }
        view.didSubmit = { [weak self] _ in
            self?.submissions += 1
            report("gpu view submission \(self?.submissions ?? 0)")
        }
        view.stateDidChange = { report("gpu view \($0)") }
    }

    /// Whether the view has drawn `count` times, and nothing more for the
    /// last few frames. The application asks once a frame.
    func hasRested(after count: Int) -> Bool {
        guard submissions == count, case .ready = view.state else {
            precondition(submissions <= count, "the view drew \(submissions) times")
            restingFrames = 0
            return false
        }
        restingFrames += 1
        return restingFrames >= 20
    }
}
