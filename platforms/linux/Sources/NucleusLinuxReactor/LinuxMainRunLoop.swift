// The C shim calls libdispatch's run-loop interface; importing Dispatch links
// libdispatch.

#if os(Linux)
import Dispatch
import Glibc
import NucleusLinuxReactorC

/// The main run loop of a Nucleus process on Linux: the main thread services
/// libdispatch's main queue, so the main actor, whose executor is that queue,
/// runs on the main thread, as the AppKit run loop makes it on macOS.
///
/// `dispatchMain()` does not: on Linux it parks the main thread and turns the
/// main queue into an ordinary serial queue that worker threads drain. Main
/// actor jobs still run one at a time, but each on whichever worker picks it
/// up, so code that depends on thread identity breaks: thread-local state,
/// libraries that require the main thread, and runtimes that record the
/// thread that created them.
package enum LinuxMainRunLoop {
    /// Run `body` on the main actor and service the main queue on the calling
    /// thread, the main thread, until `body` returns; then exit the process
    /// with the status it returned.
    ///
    /// Call from a synchronous entry point. The reactor's waits suspend the
    /// main actor as they do anywhere, and their completions resume it here.
    package static func run(
        _ body: @escaping @MainActor () async -> Int32
    ) -> Never {
        precondition(
            nucleus_linux_is_main_thread() != 0,
            "the main run loop must run on the main thread")
        Task { @MainActor in
            exit(await body())
        }
        let failure = nucleus_linux_run_main_queue()
        fatalError("main run loop failed waiting on the main queue (\(failure))")
    }
}
#endif
