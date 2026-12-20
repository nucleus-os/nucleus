// Whether a committed client buffer may be shown: the GPU work that renders
// it has finished. A commit names its buffer before that work completes,
// with an acquire point under explicit synchronization or fences in the
// DMA-BUF's implicit reservation otherwise. The update waits in its
// surface's content queue until they signal, so a frame never latches a
// buffer whose rendering it would have to wait for.

import Glibc
internal import CompositorServer
import WaylandServer
import WaylandServerDispatch

/// A descriptor that turns readable once a committed buffer is ready. It
/// is closed once it has, or with the update that carries it.
@MainActor
final class BufferReadiness {
    private var fileDescriptor: Int32

    /// Owns `descriptor`.
    init(owning descriptor: Int32) {
        fileDescriptor = descriptor
    }

    isolated deinit {
        if fileDescriptor >= 0 { close(fileDescriptor) }
    }

    /// The descriptor to wake on, until ``isReady`` has seen the buffer
    /// ready. Reading it observes nothing.
    var pendingDescriptor: Int32? { fileDescriptor >= 0 ? fileDescriptor : nil }

    /// Whether the buffer is ready, polling the descriptor until it is. The
    /// first true answer closes the descriptor, so only code that then
    /// applies or arms the update asks: a caller that learned the buffer was
    /// ready and did nothing would leave no descriptor to wake the loop.
    var isReady: Bool {
        guard fileDescriptor >= 0 else { return true }
        var entry = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard unsafe poll(&entry, 1, 0) == 1, entry.revents != 0 else { return false }
        close(fileDescriptor)
        fileDescriptor = -1
        return true
    }
}

extension WlCompositor {
    /// The readiness of the buffer a commit attaches: its acquire point's
    /// under explicit synchronization, its DMA-BUF's implicit fences
    /// otherwise. Nil when it is ready already or has nothing to wait for,
    /// as a shared-memory buffer does. The fences are asked to signal by the
    /// next latch of the outputs `outputIDs` name, the primary output's when
    /// they name none, so a driver that implements fence deadlines raises
    /// its clocks for the frame the buffer is committed to.
    func bufferReadiness(
        of buffer: WaylandResourceReference<WlBufferServer>?, acquire: ClientSyncPoint?,
        outputIDs: Set<UInt64>
    ) -> BufferReadiness? {
        let deadlineNs = scheduling.nextLatchNs(outputIDs: outputIDs)
        let descriptor: Int32?
        if let acquire {
            descriptor = acquire.timeline.readinessDescriptor(
                point: acquire.point, deadlineNs: deadlineNs)
        } else if let plane = buffer?.retainedSemanticOwner(as: DmabufBuffer.self)?.contents.planes
            .first
        {
            descriptor = withExtendedLifetime(plane) {
                scheduling.readinessDescriptor(
                    dmabufPlane: plane.descriptor.rawValue, deadlineNs: deadlineNs)
            }
        } else {
            descriptor = nil
        }
        guard let descriptor else { return nil }
        let readiness = BufferReadiness(owning: descriptor)
        return readiness.isReady ? nil : readiness
    }
}
