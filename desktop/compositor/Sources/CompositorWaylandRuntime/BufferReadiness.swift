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

/// Descriptors that have all turned readable once a committed buffer is
/// ready. Each is closed once it has, or with the update that carries them.
@MainActor
final class BufferReadiness {
    private var fileDescriptors: [Int32]

    /// Owns `descriptors`.
    init(owning descriptors: [Int32]) {
        fileDescriptors = descriptors
    }

    isolated deinit {
        for descriptor in fileDescriptors { close(descriptor) }
    }

    /// The descriptor to wake on next, until ``isReady`` has seen the buffer
    /// ready. Reading it observes nothing.
    var pendingDescriptor: Int32? { fileDescriptors.last }

    /// Whether the buffer is ready, polling the descriptors until it is. The
    /// first true answer closes the last of them, so only code that then
    /// applies or arms the update asks: a caller that learned the buffer was
    /// ready and did nothing would leave no descriptor to wake the loop.
    var isReady: Bool {
        while let descriptor = fileDescriptors.last {
            var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard unsafe poll(&entry, 1, 0) == 1, entry.revents != 0 else { return false }
            close(descriptor)
            fileDescriptors.removeLast()
        }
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
        var descriptors: [Int32] = []
        if let acquire {
            if let descriptor = acquire.timeline.readinessDescriptor(
                point: acquire.point, deadlineNs: deadlineNs)
            {
                descriptors.append(descriptor)
            }
        } else if let planes = buffer?.retainedSemanticOwner(as: DmabufBuffer.self)?.contents.planes
        {
            // Planes in one buffer share its descriptor and its fences.
            for (index, plane) in planes.enumerated()
            where !planes[..<index].contains(where: { $0.descriptor === plane.descriptor }) {
                withExtendedLifetime(plane.descriptor) {
                    if let descriptor = scheduling.readinessDescriptor(
                        dmabufPlane: plane.descriptor.rawValue, deadlineNs: deadlineNs)
                    {
                        descriptors.append(descriptor)
                    }
                }
            }
        }
        guard !descriptors.isEmpty else { return nil }
        let readiness = BufferReadiness(owning: descriptors)
        return readiness.isReady ? nil : readiness
    }
}
