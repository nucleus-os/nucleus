internal import CompositorServer

/// The session lock's security state: whether the session is locked, which
/// surfaces it lets through, and when every output has presented a locked
/// frame. `RouterSessionLockDriver` arms and disarms it as the protocol
/// object reports, and sequences the rest of the graph around it.
@MainActor
final class SessionLockGate {
    private let server: NucleusCompositorServer
    private var active = false
    private var lockedSent = false
    /// Deferred input prepared on either side of a lock transition cannot
    /// change seat state after the transition, even across a full cycle.
    private(set) var generation: UInt64 = 0
    var activeGeneration: UInt64? { active ? generation : nil }
    // nil until the backend has confirmed its first inventory. An empty
    // confirmed set is a headless session.
    private var bindings: [UInt64: UInt64]?
    // The next locked submission can precede feedback for its predecessor.
    private var pending: [UInt64: Set<UInt64>] = [:]
    private var covered: Set<UInt64> = []

    init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// Arm the gate and ask every output for a locked frame.
    func begin() {
        active = true
        lockedSent = false
        generation &+= 1
        invalidateCoverage()
        requestFrameOnEveryOutput()
    }

    /// Disarm the gate. Returns false when it was not armed.
    func end() -> Bool {
        guard active else { return false }
        active = false
        generation &+= 1
        lockedSent = false
        invalidateCoverage()
        requestFrameOnEveryOutput()
        return true
    }

    /// Whether `surfaceID` is a lock surface the armed gate admits.
    func admitsMappedLockSurface(surfaceID: UInt64) -> Bool {
        active && surfaceID != 0 && isLockSurface(surfaceID: surfaceID)
    }

    /// A VT switch may replace the hardware state even on the same
    /// connector. A pending acknowledgement needs fresh evidence on return.
    func invalidateCoverage() {
        pending.removeAll(keepingCapacity: true)
        covered.removeAll(keepingCapacity: true)
    }

    /// Only the topology owner can retire a participant, after the backend
    /// has confirmed disablement. Reusing an output id carries no coverage.
    func applyBindings(_ next: [UInt64: UInt64]) {
        let changed = next.keys.filter { bindings?[$0] != next[$0] }
        pending = pending.filter { next[$0.key] != nil && next[$0.key] == bindings?[$0.key] }
        covered = covered.filter { next[$0] != nil && next[$0] == bindings?[$0] }
        bindings = next
        if active {
            for id in changed {
                RenderBridge.requestFrame(server: server, outputId: id, reason: .lockTransition)
            }
        }
    }

    func submitted(
        outputID: UInt64, binding: UInt64, submission: UInt64, lockGeneration: UInt64?
    ) {
        guard active, !lockedSent, lockGeneration == generation,
            bindings?[outputID] == binding
        else { return }
        pending[outputID, default: []].insert(submission)
    }

    func finish(outputID: UInt64, binding: UInt64, submission: UInt64, presented: Bool) {
        guard active, bindings?[outputID] == binding,
            pending[outputID]?.remove(submission) != nil
        else { return }
        if presented { covered.insert(outputID) }
    }

    /// Each binding either flipped a submission composed under this lock
    /// or left the confirmed inventory. Send the acknowledgement once.
    func takeAcknowledgement() -> Bool {
        guard active, !lockedSent, let bindings, covered.isSuperset(of: bindings.keys)
        else { return false }
        lockedSent = true
        return true
    }

    func blocksSurface(surfaceID: UInt64) -> Bool {
        guard active else { return false }
        guard surfaceID != 0 else { return true }
        return !isLockSurface(surfaceID: surfaceID)
    }

    func isActive() -> Bool { active }

    func requestFrameOnEveryOutput() {
        RenderBridge.requestFrame(
            server: server,
            outputId: 0, reason: .lockTransition)
    }

    private func isLockSurface(surfaceID: UInt64) -> Bool {
        server.windows.window(bySurfaceObjectId: UInt32(truncatingIfNeeded: surfaceID))?.source
            == .lock
    }
}
