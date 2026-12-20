// A lease on the GPU performance service, held while the desktop has work
// the GPU must finish within a refresh. A GPU idles at clocks too low to
// compose in time, and some drivers raise them only through a privileged
// control, so the compositor asks the service to hold a floor under them
// for two kinds of demand, until both have been quiet for the hold time:
//
// - Input or a committed window animation. A window can open without
//   input, and a cold GPU can be too slow to qualify as sustained.
// - Sustained composition: frequent submissions, or continued work after
//   two GPU overruns when feedback paces the client below that rate.
//
// Occasional redraws, such as a blinking cursor, hold nothing.
//
// The lease is the connection: closing it, or the compositor dying,
// releases it. A machine without the service, or a GPU the service refuses,
// stops the compositor asking for the rest of the session.

internal import CompositorRenderRuntime
internal import CompositorServer
import Glibc
import Tracy

/// Keep only a consecutive run on one output. The ordinary cadence rule
/// still covers interleaved outputs and devices without GPU timestamps.
struct CompositionOverruns {
    private var last: (output: UInt64, generation: UInt64, flip: UInt64, refresh: UInt64)?
    private var repeated = false

    private func follows(
        output: UInt64, generation: UInt64, clock: PresentationClock, request: UInt64?
    ) -> Bool {
        guard let last, let request, last.output == output, last.generation == generation,
            last.refresh == clock.refreshNs, last.flip == clock.lastFlipNs
        else { return false }
        return request <= last.flip || request - last.flip <= last.refresh
    }

    mutating func presented(_ frame: OutputPresentation, clock: PresentationClock) {
        guard case .frame(_, let timing) = clock.flight,
            let commit = timing.commitNs, commit < timing.targetNs,
            let ready = frame.readyNs, ready > timing.targetNs,
            let gpu = frame.unblockedGpuNs, gpu > clock.refreshNs / 2
        else {
            self = Self()
            return
        }
        repeated = follows(
            output: frame.outputID, generation: frame.outputGeneration, clock: clock,
            request: timing.requestedNs)
        last = (frame.outputID, frame.outputGeneration, frame.presentationNs, clock.refreshNs)
    }

    func continues(
        output: UInt64, generation: UInt64, clock: PresentationClock, request: UInt64?
    ) -> Bool {
        repeated && follows(output: output, generation: generation, clock: clock, request: request)
    }
}

package final class GPUPerformanceLease {
    /// Where the service listens.
    package static let servicePath = "/run/nucleus/gpu-performance.sock"
    /// How long the lease outlasts the last demand.
    package static let holdNs: UInt64 = 5_000_000_000
    /// Composition is sustained when this many frames in a row fall within
    /// `sustainedRefreshes` refreshes: at least every other refresh.
    package static let sustainedFrames = 4
    package static let sustainedRefreshes: UInt64 = 8

    private let renderNode: String
    private let socketPath: String
    private let holdNs: UInt64
    private var connection: Int32 = -1
    private var lastDemandNs: UInt64 = 0
    /// When the last `sustainedFrames` frames were composed, oldest first.
    private var compositions: [UInt64] = []
    /// Whether the service is there and leases this GPU.
    private var available = true

    /// A holder for the GPU whose render node is `renderNode`, such as
    /// `renderD128`.
    package init(
        renderNode: String, socketPath: String = servicePath, holdNs: UInt64 = holdNs
    ) {
        self.renderNode = renderNode
        self.socketPath = socketPath
        self.holdNs = holdNs
    }

    deinit {
        if connection >= 0 { close(connection) }
    }

    /// Whether a lease is open.
    package var isHeld: Bool { connection >= 0 }

    /// When the lease lapses unless more demand arrives.
    package var releaseDeadlineNs: UInt64? {
        connection >= 0 ? lastDemandNs &+ holdNs : nil
    }

    /// Input or a scene commit with active animation anticipates GPU work.
    package func noteMotionDemand(nowNs: UInt64) {
        lastDemandNs = nowNs
        if connection < 0, available { open() }
    }

    /// A frame was composed on an output that refreshes every `refreshNs`.
    /// Once composition is sustained, each frame holds the lease from now
    /// for the hold time.
    package func noteComposition(
        nowNs: UInt64, refreshNs: UInt64, repeatedOverrun: Bool = false
    ) {
        if compositions.count == Self.sustainedFrames { compositions.removeFirst() }
        compositions.append(nowNs)
        if repeatedOverrun
            || (compositions.count == Self.sustainedFrames
                && nowNs &- compositions[0] <= Self.sustainedRefreshes &* refreshNs)
        {
            noteMotionDemand(nowNs: nowNs)
        }
    }

    /// Read the service's answer, and release the lease once demand has
    /// been quiet for the hold time.
    package func update(nowNs: UInt64) {
        guard connection >= 0 else { return }
        var answer: UInt8 = 0
        let count = unsafe recv(connection, &answer, 1, Int32(MSG_DONTWAIT))
        if count == 1, answer == UInt8(ascii: "0") {
            Trace.plot("gpu.lease.refused", nowNs)
            // Refused: the service floors no clock of this GPU.
            available = false
            release()
            return
        }
        if count == 1, answer == UInt8(ascii: "1") {
            // The loop observed the grant. The GPU may have sped up earlier.
            Trace.plot("gpu.lease.granted", nowNs)
        }
        if count == 0 {
            // The service ended; the next demand asks again.
            release()
            return
        }
        if nowNs >= lastDemandNs &+ holdNs { release() }
    }

    private func open() {
        let descriptor = socket(
            AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_NONBLOCK.rawValue | SOCK_CLOEXEC.rawValue),
            0)
        guard descriptor >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socketPath.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(descriptor)
            available = false
            return
        }
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            for (index, byte) in path.enumerated() { unsafe bytes[index] = byte }
        }
        let connected = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let failure = errno
            close(descriptor)
            // No service on this machine; a full backlog asks again later.
            if failure != EAGAIN { available = false }
            return
        }
        var request = Array((renderNode + "\n").utf8)
        let sent = request.withUnsafeMutableBytes {
            unsafe send(descriptor, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL))
        }
        guard sent == request.count else {
            close(descriptor)
            return
        }
        connection = descriptor
        Trace.plot("gpu.lease.requested", lastDemandNs)
    }

    private func release() {
        close(connection)
        connection = -1
    }
}
