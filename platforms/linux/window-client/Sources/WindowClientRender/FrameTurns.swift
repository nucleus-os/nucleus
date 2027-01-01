internal import BitmeadowPresentation

protocol TargetedFrame {
    /// The presentation the frame is drawn for.
    var target: FrameTarget { get set }
}

extension SurfaceFrame: TargetedFrame {}

/// The next frame of each surface, until its surface can take it.
struct FrameTurns<Frame: TargetedFrame> {
    private(set) var pending: [UInt64: Frame] = [:]

    /// Draw `frame` next. It replaces one that waits.
    mutating func add(_ frame: Frame, for surface: UInt64) { pending[surface] = frame }

    mutating func remove(_ surface: UInt64) { pending[surface] = nil }

    /// The surface can take a frame seen at `target`. One the UI sent while the
    /// frame before it was drawn was made for a time that frame shows already,
    /// so it moves on to this one. Only independent motion can take
    /// another sample. Returns whether the UI's turn is free.
    mutating func tick(
        _ surface: UInt64, at target: FrameTarget, animating: Bool,
        retained: @autoclosure () -> Frame?
    ) -> Bool {
        if pending[surface] != nil {
            pending[surface]?.target = target
            return false
        }
        if animating, var retained = retained() {
            retained.target = target
            pending[surface] = retained
        }
        return true
    }
}
