/// Where the desktop's requests of a renderer go. Each runs where the
/// renderer lives, after everything asked of it before, and answers later if
/// it answers at all.
@MainActor
package protocol RendererRequestQueue: AnyObject {
    func post(_ request: @escaping @Sendable (CompositorRenderer) -> Void)
}

/// Owns a renderer and the buffers its frames are drawn into, on a thread of
/// their own. Nothing else touches them, and they touch nothing of anyone
/// else's: values go in, and answers and drawn frames come out.
///
/// `post` and `run` share one order. `post` returns at once. `run` suspends
/// its caller, which runs other work until the answer.
///
/// Between requests the thread collects what the GPU finished, and sleeps
/// until a buffer it waits for or the next thing to look at.
actor RenderOwner {
    private let thread: RenderThread
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        unsafe thread.asUnownedSerialExecutor()
    }
    /// Nil once the renderer ended, which answers nothing more.
    private var frames: ScanoutRenderer?

    private init(on thread: RenderThread) {
        self.thread = thread
    }

    /// Start a thread and bring up what `make` returns on it. Nil when the
    /// system has no thread to give.
    static func start<Failure: Error>(
        _ make: @Sendable () throws(Failure) -> ScanoutRenderer
    ) async throws(Failure) -> RenderOwner? {
        guard let thread = RenderThread(name: "nucleus-render") else { return nil }
        let owner = RenderOwner(on: thread)
        thread.turn = { [weak owner] in owner?.assumeIsolated { $0.turn() } ?? .init() }
        try await owner.bringUp(make)
        return owner
    }

    private func bringUp<Failure: Error>(
        _ make: @Sendable () throws(Failure) -> ScanoutRenderer
    ) throws(Failure) {
        frames = try make()
    }

    /// The renderer's GPU work and buffers end on its thread, which ends
    /// after them.
    isolated deinit { thread.end() }

    /// Run `work` after everything asked before it.
    nonisolated func post(_ work: @escaping @Sendable (ScanoutRenderer) -> Void) {
        thread.perform {
            self.assumeIsolated { owner in
                if let frames = owner.frames { work(frames) }
            }
        }
    }

    /// Run `work` after everything asked before it and return its answer; nil
    /// once the renderer ended.
    func run<Answer: Sendable, Failure: Error>(
        _ work: @Sendable (ScanoutRenderer) throws(Failure) -> Answer
    ) throws(Failure) -> Answer? {
        guard let frames else { return nil }
        return try work(frames)
    }

    /// End the renderer after everything asked before, once the GPU is done
    /// with it. Nothing it was given is left on its thread when this returns.
    func end() { frames = nil }

    /// Collect what the GPU finished, and say what comes next.
    private func turn() -> RenderThread.Wait {
        guard let frames else { return .init() }
        frames.retireCompletedFrames()
        frames.renderer.pollGpuWork()
        return .init(
            descriptors: frames.awaitedFences, timeoutNs: frames.renderer.gpuWorkPollDelay)
    }
}
