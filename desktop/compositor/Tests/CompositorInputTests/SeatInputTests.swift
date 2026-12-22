import CompositorServerTypes
import NucleusConfig
import Testing

@testable import CompositorInput

private let keyboard = InputDeviceID(rawValue: 1)
private let secondKeyboard = InputDeviceID(rawValue: 2)
private let mouse = InputDeviceID(rawValue: 3)
private let keyA: UInt32 = 30
private let leftButton: UInt32 = 272

private func record(
    _ device: InputDeviceID, _ event: AcquiredInputEvent, at timestampNs: UInt64 = 1_000
) -> AcquiredInput {
    AcquiredInput(sequence: 0, device: device, timestampNs: timestampNs, event: event)
}

private func added(_ capabilities: InputDeviceCapabilities) -> AcquiredInputEvent {
    .added(InputDeviceInventory(name: "test", capabilities: capabilities))
}

private let motion = AcquiredInputEvent.motion(
    dx: 1, dy: 0, unacceleratedDx: 1, unacceleratedDy: 0)

@Suite struct InputRecordQueueTests {
    private let limits = InputServiceLimits(
        queueCapacity: 4, transitionReserve: 2, recordsPerTurn: 2)

    @Test func returnsRecordsInTheOrderAppended() {
        var queue = InputRecordQueue(limits: limits)
        for code in UInt32(1)...4 {
            queue.append(record(keyboard, .key(code: code, pressed: true)))
        }
        var codes: [UInt32] = []
        while let next = queue.removeFirst() {
            if case .key(let code, _) = next.event { codes.append(code) }
        }
        #expect(codes == [1, 2, 3, 4])
        #expect(queue.isEmpty)
    }

    @Test func keepsTheReserveForTransitions() {
        var queue = InputRecordQueue(limits: limits)
        queue.append(record(mouse, motion))
        queue.append(record(mouse, motion))
        #expect(!queue.admits(transition: false))
        #expect(queue.admits(transition: true))
        queue.append(record(mouse, .button(code: leftButton, pressed: true)))
        queue.append(record(mouse, .button(code: leftButton, pressed: false)))
        #expect(!queue.admits(transition: true))
        _ = queue.removeFirst()
        #expect(queue.admits(transition: true))
        #expect(!queue.admits(transition: false))
    }

    @Test func classifiesContinuousUpdatesAsAdjustable() {
        #expect(!motion.isTransition)
        #expect(!AcquiredInputEvent.touchMotion(slot: 0, x: 0, y: 0).isTransition)
        #expect(AcquiredInputEvent.touchUp(slot: 0).isTransition)
        #expect(AcquiredInputEvent.key(code: keyA, pressed: true).isTransition)
        #expect(AcquiredInputEvent.removed.isTransition)
    }
}

@MainActor
@Suite struct SeatInputBoundaryTests {
    @Test func passesOnlyTheSeatsFirstPressAndLastRelease() {
        let boundary = SeatInputBoundary()
        boundary.add(keyboard, capabilities: .keyboard)
        boundary.add(secondKeyboard, capabilities: .keyboard)
        let transitions = [
            boundary.key(keyA, pressed: true, from: keyboard),
            boundary.key(keyA, pressed: true, from: secondKeyboard),
            boundary.key(keyA, pressed: false, from: keyboard),
            boundary.key(keyA, pressed: false, from: secondKeyboard),
        ]
        #expect(transitions == [true, false, false, true])
    }

    @Test func ignoresARepeatedPressAndAnUnheldRelease() {
        let boundary = SeatInputBoundary()
        boundary.add(mouse, capabilities: .pointer)
        let transitions = [
            boundary.button(leftButton, pressed: false, from: mouse),
            boundary.button(leftButton, pressed: true, from: mouse),
            boundary.button(leftButton, pressed: true, from: mouse),
            boundary.button(leftButton, pressed: false, from: mouse),
        ]
        #expect(transitions == [false, true, false, true])
    }

    @Test func releasesWhatOnlyARemovedDeviceHeld() {
        let boundary = SeatInputBoundary()
        boundary.add(keyboard, capabilities: .keyboard)
        boundary.add(secondKeyboard, capabilities: .keyboard)
        _ = boundary.key(keyA, pressed: true, from: keyboard)
        _ = boundary.key(keyA, pressed: true, from: secondKeyboard)
        _ = boundary.key(42, pressed: true, from: keyboard)
        _ = boundary.key(29, pressed: true, from: keyboard)
        boundary.touch(0, down: true, from: keyboard)

        let release = boundary.remove(keyboard)
        #expect(release == SeatInputBoundary.Release(keys: [29, 42], buttons: [], touches: true))
        #expect(!boundary.knows(keyboard))
        let removedAgain = boundary.remove(keyboard)
        #expect(removedAgain == nil)
        // The other keyboard still holds A, and its release is the seat's.
        let released = boundary.key(keyA, pressed: false, from: secondKeyboard)
        #expect(released)
    }

    @Test func treatsAForgottenSourceDeviceAsStale() {
        let boundary = SeatInputBoundary()
        boundary.add(keyboard, capabilities: .keyboard)
        _ = boundary.key(keyA, pressed: true, from: keyboard)
        boundary.forgetSourceDevices()
        #expect(!boundary.knows(keyboard))
        let released = boundary.key(keyA, pressed: false, from: keyboard)
        #expect(!released)
        #expect(boundary.capabilities.isEmpty)
    }

    @Test func sharesTheSeatsKeysWithAVirtualKeyboard() {
        let boundary = SeatInputBoundary()
        boundary.add(keyboard, capabilities: .keyboard)
        let virtual = boundary.addVirtual()
        #expect(virtual.isVirtual && !keyboard.isVirtual)
        #expect(boundary.capabilities == .keyboard)
        let transitions = [
            boundary.key(keyA, pressed: true, from: virtual),
            boundary.key(keyA, pressed: true, from: keyboard),
            boundary.key(keyA, pressed: false, from: virtual),
        ]
        #expect(transitions == [true, false, false])
        // The physical keyboard still holds A, so retiring the virtual one
        // releases nothing.
        let release = boundary.remove(virtual)
        #expect(release == SeatInputBoundary.Release())
    }

    @Test func keepsAVirtualDeviceAcrossAPauseButNotWhatItHeld() {
        let boundary = SeatInputBoundary()
        let virtual = boundary.addVirtual()
        _ = boundary.button(leftButton, pressed: true, from: virtual)
        boundary.forgetSourceDevices()
        #expect(boundary.knows(virtual))
        // Its release of a button held before the pause is no transition,
        // and its next press is.
        let transitions = [
            boundary.button(leftButton, pressed: false, from: virtual),
            boundary.button(leftButton, pressed: true, from: virtual),
        ]
        #expect(transitions == [false, true])
    }
}

@Suite struct InputInterpretationTests {
    @Test func dividesMotionByTheOutputScale() {
        let snapshot = InputStreamSnapshot(cursorX: 100, cursorY: 50)
        let batch = InputEventNormalize.interpret(
            record(mouse, .motion(dx: 4, dy: -2, unacceleratedDx: 2, unacceleratedDy: -1)),
            snapshot: snapshot, scale: 2)
        #expect(batch.records.map(\.x) == [102])
        #expect(batch.records.map(\.y) == [49])
        #expect(batch.records.map(\.data2) == [Double(1).bitPattern])
        #expect(batch.needsPointerFrame)
    }

    @Test func placesATouchInItsSpace() {
        let space = TouchCoordinateSpace(x: 1_920, y: 0, width: 1_000, height: 500)
        let batch = InputEventNormalize.interpret(
            record(InputDeviceID(rawValue: 9), .touchDown(slot: 3, x: 0.25, y: 0.5)),
            snapshot: InputStreamSnapshot(), scale: 1, touchSpace: space)
        #expect(batch.records.map(\.x) == [2_170])
        #expect(batch.records.map(\.y) == [250])
        #expect(batch.records.map(\.data0) == [3])
        let unplaced = InputEventNormalize.interpret(
            record(InputDeviceID(rawValue: 9), .touchDown(slot: 3, x: 0.25, y: 0.5)),
            snapshot: InputStreamSnapshot(), scale: 1)
        #expect(unplaced.records.isEmpty)
    }

    @Test func skipsAWheelAxisThatDidNotTurn() {
        let sample = ScrollSample(
            source: .wheel,
            vertical: ScrollAxisSample(value: 0, value120: 0),
            horizontal: ScrollAxisSample(value: 15, value120: 120))
        let batch = InputEventNormalize.interpret(
            record(mouse, .scroll(sample)), snapshot: InputStreamSnapshot(), scale: 1)
        #expect(batch.records.map(\.data2) == [1])
        #expect(batch.needsPointerFrame)
    }

    @Test func placesATabletToolInTheLayout() {
        let space = TabletCoordinateSpace(x: 100, y: 200, width: 1_000, height: 400)
        var axes = TabletAxes()
        axes.x = 0.5
        axes.y = 0.25
        let event = NormalizedTabletEvent.axes(
            deviceID: TabletDeviceID(rawValue: 4), toolID: TabletToolID(rawValue: 1),
            timestampNs: 0, axes: axes)
        guard case .axes(_, _, _, let placed) = TabletCoordinateSpace.place(event, in: space)
        else { Issue.record("the event changed kind"); return }
        #expect(placed.x == 600)
        #expect(placed.y == 300)
        guard case .axes(_, _, _, let unplaced) = TabletCoordinateSpace.place(event, in: nil)
        else { Issue.record("the event changed kind"); return }
        #expect(unplaced.x == nil)
        #expect(unplaced.y == nil)
    }
}

/// Records handed over as a source acquires them, as the queue admits.
@MainActor
private final class ScriptedSource: InputRecordSource {
    var pending: [AcquiredInputEvent] = []
    var device = keyboard
    private var sequence: UInt64 = 0

    func acquire(into queue: inout InputRecordQueue) {
        while let next = pending.first, queue.admits(transition: next.isTransition) {
            pending.removeFirst()
            sequence += 1
            queue.append(
                AcquiredInput(sequence: sequence, device: device, timestampNs: 0, event: next))
        }
    }

    var holdsEvents: Bool { !pending.isEmpty }
}

/// What the seat delivers, in order.
@MainActor
private final class RecordingRouting: InputRouting {
    let inputBoundary = SeatInputBoundary()
    var delivered: [WireEventKind] = []
    var capabilities: [(pointer: Bool, keyboard: Bool, touch: Bool)] = []
    var resets = 0
    var exitOn: WireEventKind?

    func resumeSession() -> Bool { true }
    func pauseSession() -> Bool { true }
    func invalidateSerials() {}
    func resetSessionState() { resets += 1 }
    func sessionActivated() {}
    func sessionDeactivated() {}
    func publishKeymap() {}
    func updateKeyboardRepeat(_ keyboard: KeyboardConfig) {}
    func currentSnapshot() -> InputStreamSnapshot { InputStreamSnapshot() }
    func scale(at snapshot: InputStreamSnapshot) -> Double { 1 }
    func touchSpace() -> TouchCoordinateSpace? { nil }
    func tabletCoordinateSpace() -> TabletCoordinateSpace? { nil }
    func dispatch(_ gesture: NormalizedGestureEvent) {}
    func dispatchHID(_ record: WireEventRecord) -> Bool {
        delivered.append(record.kind)
        return record.kind != exitOn
    }
    func deliverPointerFrame() {}
    func addTablet(_ descriptor: TabletDeviceDescriptor) {}
    func addPad(_ descriptor: TabletPadDescriptor) {}
    func handle(_ event: NormalizedTabletEvent) {}
    func removeDevice(_ id: TabletDeviceID) {}
    func cancelTablets() {}
    func updateCapabilities(pointer: Bool, keyboard: Bool, touch: Bool) {
        capabilities.append((pointer, keyboard, touch))
    }
}

@MainActor
@Suite struct SeatInputTests {
    private let limits = InputServiceLimits(
        queueCapacity: 8, transitionReserve: 2, recordsPerTurn: 3)

    @Test func servesABoundedTurnAndReportsWhatWaits() {
        let routing = RecordingRouting()
        let seat = SeatInput(routing: routing, limits: limits)
        let source = ScriptedSource()
        source.device = mouse
        source.pending = [added(.pointer)] + Array(repeating: motion, count: 20)

        var turns = 0
        while seat.serve(source) { turns += 1 }
        turns += 1
        // Twenty-one records, three a turn.
        #expect(turns == 7)
        #expect(routing.delivered == Array(repeating: .mouseMoved, count: 20))
        #expect(!seat.holdsRecords && !source.holdsEvents)
    }

    @Test func releasesWhatARemovedKeyboardHeld() {
        let routing = RecordingRouting()
        let seat = SeatInput(routing: routing, limits: limits)
        let source = ScriptedSource()
        source.pending = [added(.keyboard), .key(code: keyA, pressed: true), .removed]
        while seat.serve(source) {}
        #expect(routing.delivered == [.keyDown, .keyUp])
        #expect(routing.capabilities.map(\.keyboard) == [true, false])
        #expect(routing.resets == 1)
    }

    @Test func dropsRecordsOfADeviceForgottenAcrossAPause() {
        let routing = RecordingRouting()
        let seat = SeatInput(routing: routing, limits: limits)
        let source = ScriptedSource()
        source.pending = [added(.keyboard), .key(code: keyA, pressed: true)]
        while seat.serve(source) {}
        seat.forgetDevices()

        // The key's release from before the pause, then the same keyboard
        // again under the number the source gives it on resume.
        source.pending = [.key(code: keyA, pressed: false), .removed]
        while seat.serve(source) {}
        source.device = secondKeyboard
        source.pending = [added(.keyboard), .key(code: keyA, pressed: true)]
        while seat.serve(source) {}
        #expect(routing.delivered == [.keyDown, .keyDown])
    }

    @Test func passesOneTransitionForAKeyHeldOnTwoKeyboards() {
        let routing = RecordingRouting()
        let seat = SeatInput(routing: routing, limits: limits)
        let source = ScriptedSource()
        source.pending = [added(.keyboard), .key(code: keyA, pressed: true)]
        while seat.serve(source) {}
        source.device = secondKeyboard
        source.pending = [
            added(.keyboard), .key(code: keyA, pressed: true), .key(code: keyA, pressed: false),
        ]
        while seat.serve(source) {}
        source.device = keyboard
        source.pending = [.key(code: keyA, pressed: false)]
        while seat.serve(source) {}
        #expect(routing.delivered == [.keyDown, .keyUp])
    }

    /// The lid is closed while any lid switch reports closed, and opens when
    /// the last one opens or goes. A pause forgets it, since libinput reports
    /// a closed lid again when it adds the device anew and nothing for an
    /// open one.
    @Test func followsTheLidSwitches() {
        let routing = RecordingRouting()
        let seat = SeatInput(routing: routing, limits: limits)
        var heard: [Bool] = []
        seat.onLidChanged = { heard.append($0) }
        let source = ScriptedSource()
        let lid = InputDeviceID(rawValue: 4)
        let dockLid = InputDeviceID(rawValue: 5)
        source.device = lid
        source.pending = [added([]), .lid(closed: true), .lid(closed: true)]
        while seat.serve(source) {}
        #expect(seat.lidClosed)
        source.device = dockLid
        source.pending = [added([]), .lid(closed: true)]
        while seat.serve(source) {}
        source.device = lid
        source.pending = [.lid(closed: false)]
        while seat.serve(source) {}
        #expect(seat.lidClosed)
        source.device = dockLid
        source.pending = [.removed]
        while seat.serve(source) {}
        #expect(!seat.lidClosed)

        source.device = lid
        source.pending = [.lid(closed: true)]
        while seat.serve(source) {}
        seat.forgetDevices()
        #expect(!seat.lidClosed)
        #expect(heard == [true, false, true, false])
        #expect(routing.delivered.isEmpty)
    }

    @Test func stopsServingOnceTheSessionExits() {
        let routing = RecordingRouting()
        routing.exitOn = .keyDown
        let seat = SeatInput(routing: routing, limits: limits)
        let source = ScriptedSource()
        source.pending = [
            added(.keyboard), .key(code: keyA, pressed: true), .key(code: 31, pressed: true),
        ]
        #expect(!seat.serve(source))
        #expect(routing.delivered == [.keyDown])
    }
}
