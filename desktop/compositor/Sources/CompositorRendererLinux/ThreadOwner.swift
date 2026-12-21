/// What lives on a thread of its own and is called nowhere else.
protocol ThreadResident: AnyObject, SendableMetatype {
    /// Do what became due while nobody asked for anything, and say what comes
    /// next.
    func turn() -> OwnerThread.Wait
}

/// Owns what lives on a thread of its own. Nothing else touches it, and it
/// touches nothing of anyone else's: values go in, and answers come out.
///
/// `post` and `run` share one order. `post` returns at once. `run` suspends
/// its caller, which runs other work until the answer.
///
/// Between requests the resident takes a turn, and the thread sleeps until
/// what that turn waits for or the next request.
actor ThreadOwner<Resident: ThreadResident> {
    private let thread: OwnerThread
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        unsafe thread.asUnownedSerialExecutor()
    }
    /// Nil once it ended, which answers nothing more.
    private var resident: Resident?

    private init(on thread: OwnerThread) {
        self.thread = thread
    }

    /// Start a thread named `name` and bring up what `make` returns on it. Nil
    /// when the system has no thread to give.
    static func start<Failure: Error>(
        named name: String, _ make: @Sendable () throws(Failure) -> Resident
    ) async throws(Failure) -> ThreadOwner? {
        guard let thread = OwnerThread(name: name) else { return nil }
        let owner = ThreadOwner(on: thread)
        thread.turn = { [weak owner] in owner?.assumeIsolated { $0.turn() } ?? .init() }
        try await owner.bringUp(make)
        return owner
    }

    private func bringUp<Failure: Error>(
        _ make: @Sendable () throws(Failure) -> Resident
    ) throws(Failure) {
        resident = try make()
    }

    /// The resident ends on its thread, which ends after it.
    isolated deinit { thread.end() }

    /// Run `work` after everything asked before it. Once the resident ended,
    /// `work` is let go of on its thread instead.
    nonisolated func post(_ work: @escaping @Sendable (Resident) -> Void) {
        thread.perform {
            self.assumeIsolated { owner in
                if let resident = owner.resident { work(resident) }
            }
        }
    }

    /// Run `work` after everything asked before it and return its answer; nil
    /// once the resident ended.
    func run<Answer: Sendable, Failure: Error>(
        _ work: @Sendable (Resident) throws(Failure) -> Answer
    ) throws(Failure) -> Answer? {
        guard let resident else { return nil }
        return try work(resident)
    }

    /// End the resident after everything asked before. Nothing it was given
    /// is left on its thread when this returns.
    func end() { resident = nil }

    /// When the piece of work its thread runs now began, on
    /// `CLOCK_MONOTONIC`; nil while the thread sleeps. Any thread reads it.
    nonisolated var busySinceNanoseconds: UInt64? { thread.busySinceNanoseconds }

    private func turn() -> OwnerThread.Wait { resident?.turn() ?? .init() }
}

/// A thread of the compositor's own that works on something, and since when.
package struct BusyOwner: Sendable, Equatable {
    package enum Role: String, Sendable {
        case renderer
        case display
    }

    package let role: Role
    /// When the piece of work it runs now began, on `CLOCK_MONOTONIC`.
    package let sinceNanoseconds: UInt64
}

/// Owns a renderer and the buffers its frames are drawn into. Between requests
/// the renderer collects what the GPU finished.
typealias RenderOwner = ThreadOwner<ScanoutRenderer>

/// Owns a display device. Between requests the device takes the kernel's page
/// flips.
typealias DisplayOwner = ThreadOwner<DRMDisplayDevice>
