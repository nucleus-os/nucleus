import Glibc
internal import BitmeadowSynchronization

@testable import CompositorRendererLinux

/// A frame's fence that signals only once the test lets it, as one does whose
/// GPU work takes long. The kernel gives user space no fence to signal, so
/// `fence` names a pipe that stays silent until `release` puts the frame's
/// own fence in its place and wakes whoever waits on the pipe.
final class HeldFence: Sendable {
    /// What a display waits for in place of the frame's own fence.
    let fence: SyncFile
    /// Keeps the pipe readable to a waiter once `fence` names another file.
    private let silent: SyncFile
    private let wake: Int32
    private let drawn = Lock<SyncFile?>(nil)

    init() throws {
        var ends: [Int32] = [-1, -1]
        try requireTrue(unsafe pipe2(&ends, O_CLOEXEC) == 0, "no pipe to hold a fence with")
        fence = SyncFile(adopting: ends[0])
        wake = ends[1]
        silent = try requireValue(SyncFile(duplicating: ends[0]), "the pipe has no duplicate")
    }

    deinit { close(wake) }

    /// Hold back `drawn`, the frame's own fence.
    func hold(_ drawn: SyncFile) { self.drawn.withLock { $0 = drawn } }

    /// Whether a frame's fence is held back.
    var isHeld: Bool { drawn.withLock { $0 != nil } && !fence.hasSignaled }

    /// Signal the fence, once the frame's own has.
    func release() throws {
        let drawn = try requireValue(drawn.withLock { $0.take() }, "no fence is held")
        var finished = pollfd(fd: drawn.fileDescriptor, events: Int16(POLLIN), revents: 0)
        try requireTrue(unsafe poll(&finished, 1, 5_000) == 1, "the GPU never drew the frame")
        try requireTrue(
            dup3(drawn.fileDescriptor, fence.fileDescriptor, O_CLOEXEC) >= 0,
            "the frame's fence did not take the pipe's place")
        var byte: UInt8 = 1
        try requireTrue(unsafe write(wake, &byte, 1) == 1, "the waiter was not woken")
    }
}
