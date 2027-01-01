internal import FrameExecution
internal import BitmeadowRendering

extension RenderCore {
    // MARK: - Room

    /// Whether the device's queue takes more work; see
    /// `SubmissionLedger.capacity`.
    var hasQueueRoom: Bool {
        if submissions.isFull { _ = pollCompletedSubmissionSerial() }
        return !submissions.isFull
    }

    /// Whether a frame or a picture found no room, in memory or in the queue.
    /// It is tried again with each pass. Hosts that make one only when woken
    /// are woken for it by `pollWork`.
    package var lacksRoom: Bool {
        !outputsLackingRoom.isEmpty || frameDriver?.imageResources.lacksRoom == true
    }

    /// How long until the host is to be woken for another try; nil while
    /// nothing lacks room.
    var roomPollDelay: UInt64? {
        guard lacksRoom else { return nil }
        // Only a poll puts off a try nobody has yet.
        return shortageRetry.remaining(at: telemetryClock.now) ?? 0
    }

    /// Keep in mind whether `report`'s output found room for its frame.
    func noteRoom(_ report: OutputFrameReport) {
        if report.outcome == .failed(.exhausted) {
            outputsLackingRoom.insert(report.outputID)
        } else {
            outputsLackingRoom.remove(report.outputID)
        }
    }

    /// Settle when what lacks room is tried again.
    func scheduleRetry() {
        if lacksRoom {
            shortageRetry.lacksRoom(at: telemetryClock.now)
        } else {
            shortageRetry.hasRoom()
        }
    }

    /// Wake the host once another try is due.
    func pollRoom() {
        if lacksRoom, shortageRetry.start(at: telemetryClock.now) {
            asyncRenderWakeSink.signalRenderWork()
        } else {
            scheduleRetry()
        }
    }
}
