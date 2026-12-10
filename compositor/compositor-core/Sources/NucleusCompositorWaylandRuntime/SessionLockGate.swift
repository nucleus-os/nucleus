internal import NucleusCompositorServer

@MainActor
private struct AwaitingLockedFrame {
    var outputID: UInt64
    var threshold: UInt64
}

/// The session lock's security state: whether the session is locked, which
/// surfaces it lets through, and when every output has presented a locked
/// frame. `RouterSessionLockDriver` arms and disarms it as the protocol
/// object reports, and sequences the rest of the graph around it.
@MainActor
final class SessionLockGate {
    private let server: NucleusCompositorServer
    private var active = false
    private var lockedSent = false
    private var awaiting: [AwaitingLockedFrame] = []

    init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// Arm the gate and ask every output for a locked frame.
    func begin() {
        active = true
        lockedSent = false
        awaiting.removeAll(keepingCapacity: true)

        for display in server.layout.displays {
            awaiting.append(
                AwaitingLockedFrame(
                    outputID: display.id,
                    threshold: display.clock.submittedSerial &+ 1
                ))
            RenderBridge.requestFrame(
                server: server,
                outputId: display.id,
                reason: .lockTransition)
        }
    }

    /// Disarm the gate. Returns false when it was not armed.
    func end() -> Bool {
        guard active else { return false }
        active = false
        lockedSent = false
        awaiting.removeAll(keepingCapacity: true)
        requestFrameOnEveryOutput()
        return true
    }

    /// Whether `surfaceID` is a lock surface the armed gate admits.
    func admitsMappedLockSurface(surfaceID: UInt64) -> Bool {
        active && surfaceID != 0 && isLockSurface(surfaceID: surfaceID)
    }

    /// Note that `outputID` presented. Returns true once, when every output
    /// has presented a locked frame and the `locked` event is due.
    func noteOutputPresented(outputID: UInt64) -> Bool {
        guard active, !lockedSent else { return false }
        guard let display = server.layout.display(id: outputID) else { return false }
        let acked = display.clock.presentedSerial
        let live = Set(server.layout.displays.map(\.id))

        awaiting.removeAll { entry in
            (entry.outputID == outputID && acked >= entry.threshold)
                || !live.contains(entry.outputID)
        }

        guard awaiting.isEmpty else { return false }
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
