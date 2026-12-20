import Glibc
internal import CompositorServer
internal import CompositorWaylandRuntime
internal import ControlProtocol
internal import ControlTransport

// Recordings: every frame an output shows, copied on the GPU into a ring of
// shared-memory slots the client reads. A recording keeps one copy waiting
// for the output's next changed frame; the reply of the frame that takes it
// queues the next, so every frame the output shows takes one. A frame that finds no
// free slot is not copied: the next recorded frame's number shows the gap,
// and the compositor never waits for the reader.

extension CompositorRuntime {
    /// Start recording `request.output`, answering with the ring.
    func beginRecording(_ request: ControlRecordRequest, id: UInt64) {
        func reject(_ message: String) {
            sendControl(
                .response(
                    id: id, .error(ControlFailure(code: .rejected, message: message))))
        }
        let output = request.output
        guard let state = desktop.outputs.states.first(where: { $0.id == output.rawValue }),
            state.pixelSize.width > 0, state.pixelSize.height > 0
        else { return reject("output \(output.rawValue) has no mode to record") }
        guard request.slots > 0, request.slots <= ControlRecordRequest.maximumSlots else {
            return reject(
                "a recording holds 1 to \(ControlRecordRequest.maximumSlots) slots, not \(request.slots)"
            )
        }
        let size = OutputRecording.size(
            width: request.width, outputWidth: UInt32(state.pixelSize.width),
            outputHeight: UInt32(state.pixelSize.height))
        let recording = ControlRecording(
            output: output, width: size.width, height: size.height, stride: size.width * 4,
            slots: request.slots)
        guard let (ring, descriptor) = ControlRecordingRing.create(recording) else {
            sendControl(
                .response(
                    id: id,
                    .error(
                        ControlFailure(
                            code: .internalTransport, message: "no memory for the recording"))))
            return
        }
        guard sendControl(.response(id: id, .recording(recording)), descriptors: [descriptor])
        else {
            close(descriptor)
            return
        }
        let started = OutputRecording(
            id: id, ring: ring, descriptor: descriptor, wayland: desktop.wayland,
            send: { [weak self] in self?.sendControl($0) ?? false },
            ended: { [weak self] in self?.recordings[id] = nil })
        recordings[id] = started
        desktop.onFrameReply = { [weak self] outputID in
            guard let self else { return }
            for recording in self.recordings.values { recording.frameReplied(on: outputID) }
        }
        started.start()
    }
}

/// One output's recording into its client's ring.
@MainActor
final class OutputRecording {
    let id: UInt64
    private let ring: ControlRecordingRing
    private let descriptor: Int32
    private let wayland: WaylandRuntime
    private let send: (CompositorControlOutbound) -> Bool
    private let ended: () -> Void
    /// The copy waiting for the output's next frame, and its slot.
    private var waiting: (copy: UInt64, slot: UInt32)?
    /// Copies a frame took that have not been delivered, by copy id, with
    /// their slots.
    private var inFlight: [UInt64: UInt32] = [:]
    private var nextSlot: UInt32 = 0
    /// Whether a frame found no free slot: the next frame's reply tries again.
    private var starved = false
    private var stopped = false

    init(
        id: UInt64, ring: ControlRecordingRing, descriptor: Int32, wayland: WaylandRuntime,
        send: @escaping (CompositorControlOutbound) -> Bool, ended: @escaping () -> Void
    ) {
        self.id = id
        self.ring = ring
        self.descriptor = descriptor
        self.wayland = wayland
        self.send = send
        self.ended = ended
    }

    isolated deinit {
        close(descriptor)
    }

    /// The recording's size: `width` wide, or the output's width when zero
    /// or wider, at the output's aspect; both even, as video encoders take
    /// them.
    static func size(
        width: UInt32, outputWidth: UInt32, outputHeight: UInt32
    ) -> (width: UInt32, height: UInt32) {
        let wide = width == 0 ? outputWidth : min(width, outputWidth)
        let even = max(2, wide & ~1)
        let tall = (Double(even) * Double(outputHeight) / Double(outputWidth)).rounded()
        return (even, max(2, UInt32(tall) & ~1))
    }

    /// Copy the frame the output shows now, then every frame after it.
    func start() {
        queue(waitsForChange: false)
    }

    /// The client closed its connection: no more copies.
    func stop() {
        guard !stopped else { return }
        stopped = true
        if let waiting { wayland.cancelFrameCopy(waiting.copy) }
        waiting = nil
        for copy in inFlight.keys { wayland.cancelFrameCopy(copy) }
        inFlight.removeAll()
    }

    /// A frame request for `outputID` has its reply: a recording a frame of
    /// its output found without a free slot tries again for the next.
    func frameReplied(on outputID: UInt64) {
        if starved, outputID == ring.recording.output.rawValue { queue(waitsForChange: true) }
    }

    private func queue(waitsForChange: Bool) {
        guard !stopped, waiting == nil else { return }
        guard let slot = freeSlot() else {
            starved = true
            return
        }
        starved = false
        let recording = ring.recording
        ring.claim(slot)
        let copy = wayland.copyFrame(
            RenderFrameCopy(
                outputID: recording.output.rawValue, width: recording.width,
                height: recording.height,
                destination: .memory(
                    fd: descriptor, offset: ring.offset(ofSlot: slot),
                    stride: Int(recording.stride)),
                waitsForChange: waitsForChange),
            taken: { [weak self] in self?.taken() }
        ) { [weak self] delivered in
            self?.delivered(delivered, slot: slot)
        }
        guard let copy else {
            ring.release(slot)
            return end(
                ControlFailure(
                    code: .rejected,
                    message: "the renderer refused to copy output \(recording.output.rawValue)"))
        }
        waiting = (copy, slot)
    }

    /// The waiting copy's frame was drawn: wait for the frame after it.
    private func taken() {
        guard let taken = waiting else { return }
        waiting = nil
        inFlight[taken.copy] = taken.slot
        queue(waitsForChange: true)
    }

    private func delivered(_ delivered: DeliveredFrameCopy?, slot: UInt32) {
        guard !stopped else { return }
        inFlight = inFlight.filter { $0.value != slot }
        if waiting?.slot == slot { waiting = nil }
        guard let delivered else {
            ring.release(slot)
            return end(
                ControlFailure(
                    code: .rejected,
                    message: "output \(ring.recording.output.rawValue) is gone"))
        }
        let output = ring.recording.output
        let frame = ControlRecordedFrame(
            slot: slot, frame: delivered.frame,
            presentation: delivered.presentation.map {
                ControlPresentation(
                    output: output, sequence: $0.sequence,
                    presentationNanoseconds: $0.presentationNs)
            },
            directScanout: delivered.directScanout)
        if !send(.recordedFrame(id: id, frame)) {
            end(
                ControlFailure(
                    code: .watchOverflow,
                    message: "the session fell behind the recording's frames"))
        }
    }

    /// The next free slot after the last one used, nil when the reader holds
    /// every slot.
    private func freeSlot() -> UInt32? {
        let count = ring.recording.slots
        for step in 0..<count {
            let slot = (nextSlot + step) % count
            // The reader can change the shared word while a copy is still
            // writing. Only our completion can relinquish a writer's slot.
            if !inFlight.values.contains(slot), ring.isFree(slot) {
                nextSlot = (slot + 1) % count
                return slot
            }
        }
        return nil
    }

    private func end(_ failure: ControlFailure) {
        guard !stopped else { return }
        stop()
        _ = send(.recordingEnded(id: id, failure))
        ended()
    }
}
