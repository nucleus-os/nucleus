// The C shim calls libdispatch's run-loop interface; importing Dispatch links
// libdispatch.

#if os(Linux)
import Dispatch
import Glibc
import LinuxReactorC

/// The main run loop of a Bitmeadow process on Linux: the main thread services
/// libdispatch's main queue, so the main actor, whose executor is that queue,
/// runs on the main thread, as the AppKit run loop makes it on macOS.
///
/// `dispatchMain()` does not: on Linux it parks the main thread and turns the
/// main queue into an ordinary serial queue that worker threads drain. Main
/// actor jobs still run one at a time, but each on whichever worker picks it
/// up, so code that depends on thread identity breaks: thread-local state,
/// libraries that require the main thread, and runtimes that record the
/// thread that created them.
///
/// The loop also waits on the descriptors registered with it, so an event
/// reaches the main actor without another thread having to run first.
package enum LinuxMainRunLoop {
    private struct Source {
        let fileDescriptor: Int32
        let handler: @MainActor () -> Void
    }

    @MainActor private static var sources: [Source] = []
    /// Whether the loop services this process's main actor. A source
    /// registered earlier is serviced once it does.
    @MainActor package private(set) static var isRunning = false

    /// Call `handler` on the main thread whenever `fileDescriptor` is
    /// readable, until it is removed. The handler must consume what made it
    /// readable, or the loop never waits again. The caller keeps the
    /// descriptor open until it removes the source.
    @MainActor
    static func addSource(fileDescriptor: Int32, handler: @escaping @MainActor () -> Void) {
        precondition(
            !sources.contains { $0.fileDescriptor == fileDescriptor },
            "descriptor \(fileDescriptor) is already a run loop source")
        sources.append(Source(fileDescriptor: fileDescriptor, handler: handler))
    }

    @MainActor
    static func removeSource(fileDescriptor: Int32) {
        sources.removeAll { $0.fileDescriptor == fileDescriptor }
    }

    /// Run `body` on the main actor and service the main queue on the calling
    /// thread, the main thread, until `body` returns; then exit the process
    /// with the status it returned.
    ///
    /// Call from a synchronous entry point. The reactor's waits suspend the
    /// main actor, and their completions resume it here.
    @MainActor
    package static func run(
        _ body: @escaping @MainActor () async -> Int32
    ) -> Never {
        precondition(
            bitmeadow_linux_is_main_thread() != 0,
            "the main run loop must run on the main thread")
        precondition(!isRunning, "the main run loop is already running")
        isRunning = true
        Task { @MainActor in
            exit(await body())
        }
        let queue = bitmeadow_linux_main_queue_handle()
        while true {
            // Clear the signal before draining: work enqueued while the drain
            // runs signals again, so the next wait cannot miss it.
            _ = bitmeadow_linux_reactor_drain_counter(queue)
            bitmeadow_linux_drain_main_queue()
            waitForWork(mainQueue: queue)
        }
    }

    /// Wait until the main queue or a source has work, and call the handlers
    /// of the sources that do. Handlers run between drains, so the jobs they
    /// enqueue run in the next one.
    @MainActor
    private static func waitForWork(mainQueue: Int32) {
        let waiting = sources
        var descriptors = [pollfd(fd: mainQueue, events: Int16(POLLIN), revents: 0)]
        for source in waiting {
            descriptors.append(
                pollfd(fd: source.fileDescriptor, events: Int16(POLLIN), revents: 0))
        }
        var result: Int32
        repeat {
            result = unsafe poll(&descriptors, nfds_t(descriptors.count), -1)
        } while result < 0 && errno == EINTR
        guard result >= 0 else {
            fatalError("main run loop failed waiting for work (\(-errno))")
        }
        for (source, descriptor) in zip(waiting, descriptors.dropFirst())
        where descriptor.revents != 0 {
            source.handler()
        }
    }
}
#endif
