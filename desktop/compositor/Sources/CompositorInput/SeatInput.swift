// SeatInput — the seat's side of input acquisition. It takes records from a
// source through a bounded queue, a bounded number each turn, and interprets
// each against the pointer, the layout and focus as they are when it does.

import BitmeadowDiagnostics

/// What hands the seat owned input records.
@MainActor
protocol InputRecordSource: AnyObject {
    /// Acquire records into `queue` until none is waiting or the next does
    /// not fit.
    func acquire(into queue: inout InputRecordQueue)
    /// Whether records are waiting that `acquire` has not taken.
    var holdsEvents: Bool { get }
}

extension InputSource: InputRecordSource {}

@MainActor
final class SeatInput {
    private let routing: any InputRouting
    private var queue: InputRecordQueue
    private var boundary: SeatInputBoundary { routing.inputBoundary }
    private var gestureNormalizer = GestureSequenceNormalizer()
    private var tabletNormalizer = TabletSequenceNormalizer()
    private var advertised: InputDeviceCapabilities = []
    /// The connectors of the displays touchscreens say they cover.
    private var touchOutputs: [InputDeviceID: String] = [:]
    /// The lid switches that reported closed.
    private var closedLids: Set<InputDeviceID> = []
    /// Whether a lid of the seat is closed: one reported closed, and has
    /// neither opened nor gone since.
    private(set) var lidClosed = false
    /// Hears `lidClosed` change.
    var onLidChanged: (@MainActor (Bool) -> Void)?

    init(routing: any InputRouting, limits: InputServiceLimits) {
        self.routing = routing
        queue = InputRecordQueue(limits: limits)
    }

    /// Interpret up to a turn's records from `source`. Returns whether input
    /// still waits, which the next turn serves without waiting for the
    /// source to become readable; false once the session exits.
    func serve(_ source: some InputRecordSource) -> Bool {
        for _ in 0..<queue.limits.recordsPerTurn {
            if queue.isEmpty { source.acquire(into: &queue) }
            guard let record = queue.removeFirst() else { return false }
            guard interpret(record) else { return false }
        }
        return !queue.isEmpty || source.holdsEvents
    }

    /// Whether records wait in the queue.
    var holdsRecords: Bool { !queue.isEmpty }

    /// End every gesture and tool sequence, forget every device the source
    /// numbered, and what every device held: the session pauses, or resumes
    /// after a pause, and the seat resets its own state. A record from a
    /// device forgotten is stale; the source adds each device again under a
    /// new number.
    func forgetDevices() {
        gestureNormalizer.cancelAll().forEach { routing.dispatch($0) }
        tabletNormalizer.cancelAll().forEach { routing.handle($0) }
        routing.cancelTablets()
        boundary.forgetSourceDevices()
        publishCapabilities()
        touchOutputs.removeAll()
        // A lid closed now reports so again when its device is added anew.
        closedLids.removeAll()
        publishLid()
    }

    /// Interpret one record. Returns false once the session exits.
    private func interpret(_ record: AcquiredInput) -> Bool {
        switch record.event {
        case .added(let inventory):
            add(record.device, inventory)
            return true
        case .removed:
            return remove(record.device, at: record.timestampNs)
        default:
            break
        }
        guard boundary.knows(record.device) else { return true }
        switch record.event {
        case .key(let code, let pressed):
            guard boundary.key(code, pressed: pressed, from: record.device) else { return true }
        case .button(let code, let pressed):
            guard boundary.button(code, pressed: pressed, from: record.device) else {
                return true
            }
        case .touchDown(let slot, _, _):
            boundary.touch(slot, down: true, from: record.device)
        case .touchUp(let slot):
            boundary.touch(slot, down: false, from: record.device)
        case .touchCancel:
            boundary.touchesCancelled(from: record.device)
        case .gesture(let sample):
            gestureNormalizer.normalize(sample).forEach { routing.dispatch($0) }
            return true
        case .tablet(let sample):
            let space = routing.tabletCoordinateSpace()
            for event in tabletNormalizer.normalize(sample) {
                routing.handle(TabletCoordinateSpace.place(event, in: space))
            }
            return true
        case .lid(let closed):
            if closed {
                closedLids.insert(record.device)
            } else {
                closedLids.remove(record.device)
            }
            publishLid()
            return true
        case .motion, .scroll, .touchMotion, .touchFrame, .added, .removed:
            break
        }
        return deliver(record)
    }

    /// Deliver a keyboard, pointer or touch record as the pointer, layout
    /// and focus are now. Returns false once the session exits.
    private func deliver(_ record: AcquiredInput) -> Bool {
        let snapshot = routing.currentSnapshot()
        let batch = InputEventNormalize.interpret(
            record, snapshot: snapshot,
            touchSpace: routing.touchSpace(output: touchOutputs[record.device]))
        for wire in batch.records {
            guard routing.dispatchHID(wire) else { return false }
        }
        if batch.needsPointerFrame { routing.deliverPointerFrame() }
        return true
    }

    private func add(_ device: InputDeviceID, _ inventory: InputDeviceInventory) {
        boundary.add(device, capabilities: inventory.capabilities)
        touchOutputs[device] = inventory.output
        BitmeadowLogger(subsystem: "input").info(
            "added \(inventory.name) keyboard=\(inventory.capabilities.contains(.keyboard)) "
                + "pointer=\(inventory.capabilities.contains(.pointer)) "
                + "touch=\(inventory.capabilities.contains(.touch))")
        if inventory.capabilities.contains(.tabletTool), let tablet = inventory.tablet {
            routing.addTablet(tablet)
        }
        if inventory.capabilities.contains(.tabletPad), let pad = inventory.pad {
            routing.addPad(pad)
        }
        publishCapabilities()
    }

    /// Forget a removed device and release what it held. Returns false once
    /// the session exits.
    private func remove(_ device: InputDeviceID, at timestampNs: UInt64) -> Bool {
        touchOutputs[device] = nil
        if closedLids.remove(device) != nil { publishLid() }
        guard let release = boundary.remove(device) else { return true }
        if let cancellation = gestureNormalizer.deviceRemoved(device.gestureDevice) {
            routing.dispatch(cancellation)
        }
        tabletNormalizer.deviceRemoved(device.tabletDevice).forEach { routing.handle($0) }
        routing.removeDevice(device.tabletDevice)
        var releases = release.keys.map { AcquiredInputEvent.key(code: $0, pressed: false) }
        releases += release.buttons.map { .button(code: $0, pressed: false) }
        if release.touches { releases.append(.touchCancel) }
        for event in releases {
            let record = AcquiredInput(
                sequence: 0, device: device, timestampNs: timestampNs, event: event)
            guard deliver(record) else { return false }
        }
        publishCapabilities()
        return true
    }

    private func publishLid() {
        let closed = !closedLids.isEmpty
        guard closed != lidClosed else { return }
        lidClosed = closed
        BitmeadowLogger(subsystem: "input").info("lid \(closed ? "closed" : "open")")
        onLidChanged?(closed)
    }

    private func publishCapabilities() {
        let next = boundary.capabilities
        guard next != advertised else { return }
        let routed: InputDeviceCapabilities = [.pointer, .keyboard, .touch]
        if !advertised.intersection(routed).subtracting(next).isEmpty {
            // Clear focus, implicit grabs, pressed keys, and active touches
            // before withdrawing the corresponding capability.
            routing.resetSessionState()
        }
        advertised = next
        routing.updateCapabilities(
            pointer: next.contains(.pointer), keyboard: next.contains(.keyboard),
            touch: next.contains(.touch))
    }
}
