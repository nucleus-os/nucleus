/// Nucleus's archive holds a class of this name in a module of this name. The
/// application's own must link beside it and run in its place.
public final class FrameDriver {
    public let frames: Int

    public init(frames: Int) {
        self.frames = frames
    }
}
