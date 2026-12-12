/// The Swift wl_buffer owner binds each use to the originating connection's
/// ordered worker stream. No borrowed protocol resource crosses that boundary.
@MainActor
package final class WaylandShmBuffer {
    private let buffer: ShmBuffer
    private let workers: ShmWorkers
    private let failed: @MainActor (ShmFailure) -> Void

    init(
        _ buffer: ShmBuffer, workers: ShmWorkers, failed: @escaping @MainActor (ShmFailure) -> Void
    ) {
        self.buffer = buffer
        self.workers = workers
        self.failed = failed
    }

    package var metadata: WaylandShmMetadata { buffer.layout.metadata }
    package var disconnected: Bool { buffer.disconnected }

    package func read(
        update: WaylandShmUpdate? = nil,
        retire: @escaping @MainActor () -> Void,
        completed: @escaping @MainActor () -> Void
    ) -> WaylandShmRead? {
        WaylandShmRead(
            buffer: buffer, on: workers, update: update, retire: retire,
            completed: completed, failed: failed)
    }

    /// Take a retained, immutable readback at copy completion. Cancellation
    /// reports failure only when no more writes can reach the destination.
    package func write(
        width: Int, height: Int, sourceStride: Int,
        rows: @escaping @Sendable ((borrowing Span<UInt8>) -> Bool) -> Bool,
        finished: @escaping @MainActor (Bool) -> Void
    ) -> (@MainActor () -> Void)? {
        guard width == metadata.width, height == metadata.height,
            let ticket = buffer.capture(
                on: workers, sourceStride: sourceStride, rows: rows,
                finish: { result in
                    switch result {
                    case .success: finished(true)
                    case .failure: finished(false)
                    }
                })
        else { return nil }
        ticket.cancelledRetirement = { finished(false) }
        return { ticket.cancel() }
    }
}
