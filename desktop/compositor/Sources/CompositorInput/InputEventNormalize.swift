// InputEventNormalize — read libinput's keyboard, pointer and touch events
// into owned records, and interpret a record into the compositor's wire
// `WireEventRecord` stream: the Quartz-shaped records (kind + flags + absolute
// location + packed `data0..3`) the Swift `EventServer` consumes.
//
// Both halves are pure: neither advances stream state. Interpretation reads
// the current cursor/flags/button snapshot the seat threads in, at the moment
// the seat takes the record, never when the source read it.

import CompositorInputC
package import CompositorServerTypes

/// The stream state a translation reads: the central cursor/flags plus the button
/// state that decides whether motion is a move or a drag.
package struct InputStreamSnapshot {
    package init(
        cursorX: Double = 0, cursorY: Double = 0, flags: UInt64 = 0,
        leftDown: Bool = false, rightDown: Bool = false, otherCount: UInt8 = 0
    ) {
        self.cursorX = cursorX
        self.cursorY = cursorY
        self.flags = flags
        self.leftDown = leftDown
        self.rightDown = rightDown
        self.otherCount = otherCount
    }

    package var cursorX: Double = 0
    package var cursorY: Double = 0
    var flags: UInt64 = 0
    var leftDown: Bool = false
    var rightDown: Bool = false
    var otherCount: UInt8 = 0

    package var dragKind: WireEventKind {
        if leftDown { return .leftMouseDragged }
        if rightDown { return .rightMouseDragged }
        if otherCount > 0 { return .otherMouseDragged }
        return .mouseMoved
    }
}

/// Up to three records (a scroll event can carry both axes) plus whether a
/// `wl_pointer.frame` must follow the batch.
struct NormalizedEventBatch {
    var records: [WireEventRecord] = []
    var needsPointerFrame: Bool = false
}

package struct TouchCoordinateSpace {
    package init(x: Double, y: Double, width: UInt32, height: UInt32) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    var x: Double
    var y: Double
    var width: UInt32
    var height: UInt32
}

enum InputEventNormalize {
    /// Read a keyboard, pointer or touch event and when it happened, in
    /// microseconds on `CLOCK_MONOTONIC`; nil for another kind of event.
    /// A touch position is a fraction of the device's extent.
    @unsafe static func acquire(
        _ event: OpaquePointer
    ) -> (event: AcquiredInputEvent, timeUsec: UInt64)? {
        let type = unsafe libinput_event_get_type(event)
        switch type {
        case LIBINPUT_EVENT_KEYBOARD_KEY:
            guard let kb = unsafe libinput_event_get_keyboard_event(event) else { return nil }
            let pressed =
                unsafe libinput_event_keyboard_get_key_state(kb) == LIBINPUT_KEY_STATE_PRESSED
            return unsafe (
                .key(code: libinput_event_keyboard_get_key(kb), pressed: pressed),
                libinput_event_keyboard_get_time_usec(kb)
            )

        case LIBINPUT_EVENT_POINTER_MOTION:
            guard let ptr = unsafe libinput_event_get_pointer_event(event) else { return nil }
            return unsafe (
                .motion(
                    dx: libinput_event_pointer_get_dx(ptr),
                    dy: libinput_event_pointer_get_dy(ptr),
                    unacceleratedDx: libinput_event_pointer_get_dx_unaccelerated(ptr),
                    unacceleratedDy: libinput_event_pointer_get_dy_unaccelerated(ptr)),
                libinput_event_pointer_get_time_usec(ptr)
            )

        case LIBINPUT_EVENT_POINTER_BUTTON:
            guard let ptr = unsafe libinput_event_get_pointer_event(event) else { return nil }
            let pressed =
                unsafe libinput_event_pointer_get_button_state(ptr) == LIBINPUT_BUTTON_STATE_PRESSED
            return unsafe (
                .button(code: libinput_event_pointer_get_button(ptr), pressed: pressed),
                libinput_event_pointer_get_time_usec(ptr)
            )

        case LIBINPUT_EVENT_POINTER_SCROLL_WHEEL,
            LIBINPUT_EVENT_POINTER_SCROLL_FINGER,
            LIBINPUT_EVENT_POINTER_SCROLL_CONTINUOUS:
            guard let ptr = unsafe libinput_event_get_pointer_event(event) else { return nil }
            let isWheel = type == LIBINPUT_EVENT_POINTER_SCROLL_WHEEL
            func axis(_ axis: libinput_pointer_axis) -> ScrollAxisSample? {
                guard unsafe libinput_event_pointer_has_axis(ptr, axis) != 0 else { return nil }
                return unsafe ScrollAxisSample(
                    value: libinput_event_pointer_get_scroll_value(ptr, axis),
                    value120: isWheel
                        ? Int32(libinput_event_pointer_get_scroll_value_v120(ptr, axis).rounded())
                        : 0)
            }
            let sample = ScrollSample(
                source: isWheel
                    ? .wheel : type == LIBINPUT_EVENT_POINTER_SCROLL_FINGER ? .finger : .continuous,
                vertical: axis(LIBINPUT_POINTER_AXIS_SCROLL_VERTICAL),
                horizontal: axis(LIBINPUT_POINTER_AXIS_SCROLL_HORIZONTAL))
            return unsafe (.scroll(sample), libinput_event_pointer_get_time_usec(ptr))

        case LIBINPUT_EVENT_TOUCH_DOWN, LIBINPUT_EVENT_TOUCH_MOTION,
            LIBINPUT_EVENT_TOUCH_UP, LIBINPUT_EVENT_TOUCH_CANCEL, LIBINPUT_EVENT_TOUCH_FRAME:
            guard let touch = unsafe libinput_event_get_touch_event(event) else { return nil }
            let time = unsafe libinput_event_touch_get_time_usec(touch)
            switch type {
            case LIBINPUT_EVENT_TOUCH_DOWN, LIBINPUT_EVENT_TOUCH_MOTION:
                // The transform is linear in the extent it maps to, so a unit
                // extent gives the fraction any output's extent scales.
                let slot = unsafe libinput_event_touch_get_seat_slot(touch)
                let x = unsafe libinput_event_touch_get_x_transformed(touch, 1)
                let y = unsafe libinput_event_touch_get_y_transformed(touch, 1)
                return (
                    type == LIBINPUT_EVENT_TOUCH_DOWN
                        ? .touchDown(slot: slot, x: x, y: y) : .touchMotion(slot: slot, x: x, y: y),
                    time
                )
            case LIBINPUT_EVENT_TOUCH_UP:
                return unsafe (.touchUp(slot: libinput_event_touch_get_seat_slot(touch)), time)
            case LIBINPUT_EVENT_TOUCH_CANCEL:
                return (.touchCancel, time)
            default:
                return (.touchFrame, time)
            }

        default:
            return nil
        }
    }

    private static func record(
        kind: WireEventKind, snapshot: InputStreamSnapshot,
        timestampNs: UInt64, x: Double, y: Double
    ) -> WireEventRecord {
        var r = WireEventRecord()
        r.kind = kind
        r.flags = snapshot.flags
        r.timestampNs = timestampNs
        r.x = x
        r.y = y
        return r
    }

    /// Interpret a keyboard, pointer or touch record against the pointer, the
    /// output's `scale` under it and the extent touches map to. Other
    /// records interpret to nothing.
    static func interpret(
        _ input: AcquiredInput, snapshot: InputStreamSnapshot,
        scale: Double, touchSpace: TouchCoordinateSpace? = nil
    ) -> NormalizedEventBatch {
        let s = scale > 0 ? scale : 1.0
        let time = input.timestampNs
        var batch = NormalizedEventBatch()

        switch input.event {
        case .key(let code, let pressed):
            var r = record(
                kind: pressed ? .keyDown : .keyUp, snapshot: snapshot, timestampNs: time,
                x: snapshot.cursorX, y: snapshot.cursorY)
            r.data0 = UInt64(code)
            r.data1 = 0  // not a repeat
            batch.records.append(r)

        case .motion(let dx, let dy, let unacceleratedDx, let unacceleratedDy):
            // Unaccelerated deltas are pre-acceleration; the output scale is
            // acceleration-independent, so the same divisor applies to both pairs.
            let dx = dx / s
            let dy = dy / s
            var r = record(
                kind: snapshot.dragKind, snapshot: snapshot, timestampNs: time,
                x: snapshot.cursorX + dx, y: snapshot.cursorY + dy)
            r.data0 = dx.bitPattern
            r.data1 = dy.bitPattern
            r.data2 = (unacceleratedDx / s).bitPattern
            r.data3 = (unacceleratedDy / s).bitPattern
            batch.records.append(r)
            batch.needsPointerFrame = true

        case .button(let code, let pressed):
            var r = record(
                kind: buttonKind(button: code, pressed: pressed), snapshot: snapshot,
                timestampNs: time, x: snapshot.cursorX, y: snapshot.cursorY)
            r.data0 = UInt64(code)
            r.data1 = 1  // click_state
            batch.records.append(r)
            batch.needsPointerFrame = true

        case .scroll(let sample):
            for (orientation, axis) in [(UInt64(0), sample.vertical), (1, sample.horizontal)] {
                guard let axis else { continue }
                // Wheel zero-delta + zero-v120 is not a real notch. Finger and
                // continuous zero-delta is meaningful (emits axis_stop).
                if sample.source == .wheel && axis.value == 0 && axis.value120 == 0 { continue }
                var r = record(
                    kind: .scrollWheel, snapshot: snapshot, timestampNs: time,
                    x: snapshot.cursorX, y: snapshot.cursorY)
                r.data0 = axis.value.bitPattern
                r.data1 = UInt64(UInt32(bitPattern: axis.value120))
                r.data2 = orientation
                r.data3 = sample.source.rawValue
                batch.records.append(r)
            }
            batch.needsPointerFrame = !batch.records.isEmpty

        case .touchDown(let slot, let x, let y), .touchMotion(let slot, let x, let y):
            guard let space = touchSpace, space.width > 0, space.height > 0 else { return batch }
            let isDown = if case .touchDown = input.event { true } else { false }
            var r = record(
                kind: isDown ? .touchDown : .touchMotion, snapshot: snapshot, timestampNs: time,
                x: space.x + x * Double(space.width), y: space.y + y * Double(space.height))
            r.data0 = UInt64(UInt32(bitPattern: slot))
            batch.records.append(r)

        case .touchUp(let slot):
            var r = record(
                kind: .touchUp, snapshot: snapshot, timestampNs: time,
                x: snapshot.cursorX, y: snapshot.cursorY)
            r.data0 = UInt64(UInt32(bitPattern: slot))
            batch.records.append(r)

        case .touchCancel:
            batch.records.append(
                record(
                    kind: .touchCancel, snapshot: snapshot, timestampNs: time,
                    x: snapshot.cursorX, y: snapshot.cursorY))

        case .touchFrame:
            batch.records.append(
                record(
                    kind: .touchFrame, snapshot: snapshot, timestampNs: time,
                    x: snapshot.cursorX, y: snapshot.cursorY))

        case .added, .removed, .gesture, .tablet, .lid:
            break
        }
        return batch
    }

    /// evdev BTN_LEFT (272) / BTN_RIGHT (273) map to the left/right kinds; all else
    /// is an "other" button.
    private static func buttonKind(button: UInt32, pressed: Bool) -> WireEventKind {
        switch button {
        case 272: return pressed ? .leftMouseDown : .leftMouseUp
        case 273: return pressed ? .rightMouseDown : .rightMouseUp
        default: return pressed ? .otherMouseDown : .otherMouseUp
        }
    }
}
