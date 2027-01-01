internal import Android
internal import AndroidC
internal import BitmeadowSynchronization

extension AndroidRegistration {
    static var initial: AndroidRegistration? { nil }

    private static let applications = Lock<[String: AndroidRegistration]>([:])

    package static func install(_ entries: [String: AndroidRegistration]) {
        applications.withLock {
            precondition(
                $0.isEmpty && !entries.isEmpty, "Missing or duplicate application registration")
            $0 = entries
        }
    }

    static func lookup(_ name: String) -> AndroidRegistration? {
        applications.withLock { $0[name] }
    }
}

extension AndroidRenderChannel {
    package func selectApplication(_ name: String, validation: Bool) -> Int32 {
        guard let registration = AndroidRegistration.lookup(name) else { return -1 }
        let notify = AndroidRenderWakeSink()
        return state.withLock {
            guard $0.generation == 0, $0.registration == nil else { return -1 }
            $0.registration = registration
            $0.validation = validation
            $0.interruptFirstSubmission = $0.reference
            if $0.reference {
                $0.checkpoint = { channel, generation, stage in
                    channel.holdReferenceFrame(generation, at: stage)
                    return stage != .submitted || channel.acceptSubmission(generation)
                }
            }
            $0.notifyUI = notify
            return notify.descriptor
        }
    }

    // Advance only the selected owner to its barrier. Choreographer and
    // lifecycle delivery stay live even when no recording can proceed.
    package func referenceStall(_ stage: Int32) -> Bool {
        precondition(bitmeadow_android_current_thread_id() == uiThread)
        guard let mode = ReferenceStall(rawValue: stage) else { return false }
        let wake = state.withLock { state -> AndroidRenderWakeSink? in
            guard state.reference, let lease = state.lease, !state.interruptFirstSubmission,
                state.surfaceLoss == nil, state.barrier == nil,
                (state.stall == .none) != (mode == .none)
            else { return nil }
            state.stall = mode
            state.report.frozen = false
            if mode == .none {
                state.report.recovery = state.report.published
            } else {
                state.report.heldRevision = 0
                state.report.replacements = 0
                state.report.samples = 0
                state.report.recovery = 0
                state.report.recovered = 0
            }
            return lease.wake
        }
        wake?.signalRenderWork()
        return wake != nil
    }

    package func armSurfaceLoss(_ stage: Int32) -> Bool {
        precondition(bitmeadow_android_current_thread_id() == uiThread)
        guard let hold = ReferenceHold(rawValue: stage) else { return false }
        return state.withLock {
            guard $0.reference, $0.lease != nil, !$0.interruptFirstSubmission, $0.stall == .none,
                $0.surfaceLoss == nil, $0.barrier == nil
            else { return false }
            $0.surfaceLoss = hold
            return true
        }
    }

    // Only the smoke scene installs these holds. The UI never waits. Give
    // each hold its own descriptor so a late signal cannot release the next.
    private func holdReferenceFrame(_ generation: Int64, at stage: ReferenceHold) {
        let barrier = AndroidRenderWakeSink()
        let notify = state.withLock { state -> AndroidRenderWakeSink? in
            guard state.generation == generation,
                state.surfaceLoss == stage
                    || (state.interruptFirstSubmission
                        && (stage == .submitted || (stage == .queued && !state.recordingChecked)))
            else { return nil }
            state.barrier = barrier
            state.recordingChecked = true
            return state.notifyUI
        }
        guard let notify else { return }
        notify.signalRenderWork()
        var descriptor = pollfd(fd: barrier.descriptor, events: Int16(POLLIN), revents: 0)
        var result: Int32
        repeat {
            result = unsafe poll(&descriptor, 1, 10_000)
        } while result < 0 && errno == EINTR
        precondition(result == 1 && barrier.isPending, "reference frame missed UI input")
    }

    package var referenceHeld: Bool { state.withLock { $0.barrier != nil } }

    package func releaseReferenceFrame() {
        precondition(bitmeadow_android_current_thread_id() == uiThread)
        let barrier = state.withLock { state in
            defer { state.barrier = nil }
            return state.barrier
        }
        barrier?.signalRenderWork()
    }

    // The qualification scene loses its first device after real GPU
    // submission. Exercise discard and recreation without a driver reset.
    private func acceptSubmission(_ generation: Int64) -> Bool {
        state.withLock {
            guard $0.generation == generation else { return false }
            if $0.interruptFirstSubmission {
                $0.interruptFirstSubmission = false
                return false
            }
            return true
        }
    }
}
