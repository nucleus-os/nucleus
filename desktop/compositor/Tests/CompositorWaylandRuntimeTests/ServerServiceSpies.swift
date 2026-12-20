import CompositorServer
import Glibc

/// Client synchronization over descriptors a test supplies. It records the
/// timelines clients import and when the last reference to each goes away.
@MainActor
final class ClientSynchronizationSpy: ClientSynchronization {
    final class Timeline: ClientTimeline {
        /// Its place in import order.
        let index: Int
        private(set) var signaled: [UInt64] = []
        /// Every point's fence: each request gets a duplicate of it. Nil is a
        /// point no fence has reached.
        var fence: Int32?
        /// What every point's readiness waits on: each request gets a
        /// duplicate of it. Nil is rendering that has finished.
        var readiness: Int32?
        private let onRelease: (Int) -> Void

        init(index: Int, onRelease: @escaping (Int) -> Void) {
            self.index = index
            self.onRelease = onRelease
        }

        isolated deinit { onRelease(index) }

        func signal(point: UInt64) { signaled.append(point) }
        func fence(at _: UInt64) -> RenderDescriptor? {
            fence.map { RenderDescriptor(adopting: dup($0)) }
        }
        func readinessDescriptor(point _: UInt64, deadlineNs _: UInt64) -> Int32? {
            readiness.map { dup($0) }
        }
    }

    private(set) var imported: [Timeline] = []
    private(set) var released: [Int] = []
    /// What a DMA-BUF's readiness waits on: each request gets a duplicate of
    /// it. Nil reports nothing to wait for.
    var dmabufReadiness: Int32?
    /// The deadline each DMA-BUF asked its fences to signal by.
    private(set) var readinessDeadlines: [UInt64] = []

    func importTimeline(fd _: Int32) -> (any ClientTimeline)? {
        let timeline = Timeline(index: imported.count) { [weak self] in
            self?.released.append($0)
        }
        imported.append(timeline)
        return timeline
    }

    func readinessDescriptor(dmabufPlane _: Int32, deadlineNs: UInt64) -> Int32? {
        readinessDeadlines.append(deadlineNs)
        return dmabufReadiness.map { dup($0) }
    }

    /// Stop holding the timelines, so only protocol objects and sync points
    /// keep them.
    func forgetImported() -> [ObjectIdentifier] {
        defer { imported.removeAll() }
        return imported.map { ObjectIdentifier($0) }
    }
}

/// Outputs that take every control and record it.
@MainActor
final class OutputControlsSpy: OutputControls {
    private(set) var gammaRamp: RenderGammaRamp?
    private(set) var clearedOutputID: UInt64?

    func scanoutTranche(outputID _: UInt64) -> RenderDmabufScanoutTranche? { nil }
    func gammaRampSize(outputID _: UInt64) -> UInt32 { 256 }
    func applyGamma(_ ramp: RenderGammaRamp) -> Bool {
        gammaRamp = ramp
        return true
    }
    func clearGamma(outputID: UInt64) { clearedOutputID = outputID }
    func forcePresent(outputID _: UInt64) {}
}
