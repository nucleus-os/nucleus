#if os(Linux)
import Dispatch
import Glibc
internal import BitmeadowRendering
internal import WindowClientProcessC
internal import BitmeadowSynchronization

/// Thread-safe eventfd wake owned by a Wayland client's event loop: the
/// renderer signals it from any thread when asynchronous render work
/// completes, and the loop polls its descriptor.
package final class BitmeadowDesktopRenderWakeSink: AsyncRenderWakeSink {
    private struct State: Sendable {
        var fileDescriptor: Int32
    }

    private let state: Lock<State>

    package var fileDescriptor: Int32 {
        state.withLock { $0.fileDescriptor }
    }

    package init?() {
        let fd = bitmeadow_window_client_create_render_wake_fd()
        guard fd >= 0 else { return nil }
        state = Lock(State(fileDescriptor: fd))
    }

    deinit {
        shutdown()
    }

    package nonisolated func signalRenderWork() {
        state.withLock { state in
            guard state.fileDescriptor >= 0 else { return }
            // Serialize the syscall with close so a late producer cannot write
            // through a recycled descriptor number.
            _ = bitmeadow_window_client_signal_render_wake(state.fileDescriptor)
        }
    }

    package func drain() -> Bool {
        state.withLock { state in
            guard state.fileDescriptor >= 0 else { return false }
            return bitmeadow_window_client_consume_render_wake(state.fileDescriptor) > 0
        }
    }

    package nonisolated func shutdown() {
        state.withLock { state in
            guard state.fileDescriptor >= 0 else { return }
            close(state.fileDescriptor)
            state.fileDescriptor = -1
        }
    }
}

package func runDesktopRenderWakeThreadSanitizerHarness() {
    let producerCount = 8
    let requestsPerProducer = 2_048
    var exercisedDescriptorReuse = false

    for _ in 0..<64 {
        guard let sink = BitmeadowDesktopRenderWakeSink() else {
            fatalError("failed to create the render wake sink")
        }
        let originalDescriptor = sink.fileDescriptor
        let group = DispatchGroup()
        for _ in 0..<producerCount {
            group.enter()
            DispatchQueue.global().async {
                for _ in 0..<requestsPerProducer {
                    sink.signalRenderWork()
                }
                group.leave()
            }
        }
        group.enter()
        DispatchQueue.global().async {
            sink.shutdown()
            group.leave()
        }
        group.wait()
        sink.shutdown()

        let replacement = bitmeadow_window_client_create_render_wake_fd()
        precondition(replacement >= 0)
        exercisedDescriptorReuse =
            exercisedDescriptorReuse
            || replacement == originalDescriptor
        for _ in 0..<256 { sink.signalRenderWork() }
        precondition(
            bitmeadow_window_client_consume_render_wake(replacement) == 0,
            "a late render wake targeted a recycled descriptor")
        close(replacement)
    }

    precondition(
        exercisedDescriptorReuse,
        "render-wake stress did not exercise descriptor-number reuse")
}
#endif
