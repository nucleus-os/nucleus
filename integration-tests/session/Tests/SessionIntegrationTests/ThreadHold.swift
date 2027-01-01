import Foundation
import Glibc
import SessionTestSupport
import Testing
import ThreadHoldC

/// Keeps one thread of a session stopped. The thread that stops another has to
/// be the one that lets it go, so each hold has one of its own.
struct ThreadHold {
    /// Whose thread to stop.
    enum Owner: CustomStringConvertible {
        case renderer
        /// The thread that commits the frames of the display device at the
        /// primary node.
        case display(String)
        /// The main thread of the process the others are in.
        case desktop

        /// The name the compositor gives the thread, or that of a thread of
        /// its process.
        var threadName: String {
            switch self {
            case .renderer, .desktop: "bitmeadow-render"
            case .display(let node):
                // The kernel keeps 15 bytes of a thread's name.
                String(("display-" + (node as NSString).lastPathComponent).prefix(15))
            }
        }

        var description: String {
            switch self {
            case .renderer: "renderer"
            case .display(let node): "display of \(node)"
            case .desktop: "desktop"
            }
        }
    }

    /// When the thread was known to have stopped, on `CLOCK_MONOTONIC`.
    let startNs: UInt64
    private let end = DispatchSemaphore(value: 0)

    /// Let the thread go on. Only the first call does anything.
    func release() { end.signal() }

    /// The session's thread named `name`.
    @MainActor
    private static func thread(
        named name: String, of session: TestSession
    ) -> (process: pid_t, thread: pid_t)? {
        let found = session.sessionProcesses.flatMap { process in
            let tasks = "/proc/\(process)/task"
            return ((try? FileManager.default.contentsOfDirectory(atPath: tasks)) ?? [])
                .filter {
                    (try? String(contentsOfFile: "\(tasks)/\($0)/comm", encoding: .utf8))
                        == name + "\n"
                }
                .compactMap { pid_t($0) }.map { (process: process, thread: $0) }
        }
        // Those it starts, as a GPU driver does on it, take its name and come
        // after it.
        return found.min { $0.thread < $1.thread }
    }

    /// Stop `owner`'s thread where it sleeps with nothing to do.
    @MainActor
    static func idle(_ owner: Owner, in session: TestSession) async throws -> ThreadHold {
        let name = owner.threadName
        let found = try #require(
            Self.thread(named: name, of: session), "the session has no thread named \(name)")
        let process = found.process
        let thread: pid_t
        if case .desktop = owner { thread = process } else { thread = found.thread }
        return try await withCheckedThrowingContinuation { stopped in
            Thread.detachNewThread {
                let deadline = monotonicNS() + 10_000_000_000
                var result: Int32 = 0
                while result == 0, monotonicNS() < deadline {
                    result = bitmeadow_hold_idle_thread(process, thread)
                    if result == 0 { usleep(200) }
                }
                guard result == 1 else {
                    stopped.resume(
                        throwing: TestSessionFailure(
                            result == 0
                                ? "the \(owner) never slept"
                                : "stopping the \(owner): errno \(-result)"))
                    return
                }
                let hold = ThreadHold(startNs: monotonicNS())
                stopped.resume(returning: hold)
                hold.end.wait()
                bitmeadow_release_thread(thread)
            }
        }
    }
}
