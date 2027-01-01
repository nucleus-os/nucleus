import Foundation
import Glibc

/// A keyboard, pointer or touchpad on the kernel's input subsystem, made through
/// uinput and named so the test seat's udev rule assigns it to that seat.
/// libinput on the test seat reads it as it reads a physical device; the
/// desktop on `seat0` never sees it. Removed with this object.
@safe package final class TestSeatInputDevice {
    /// The prefix of every name the udev rule of this process's test seat
    /// matches.
    package static let namePrefix = "bitmeadow-test-\(TestSession.seatNumber)-"
    /// The prefix of a device for a session on the machine's own seat,
    /// which the test seat's rule leaves on `seat0`.
    package static let ownSeatNamePrefix = "bitmeadow-seat-test-"

    /// Linux evdev codes from linux/input-event-codes.h.
    package enum Code {
        package static let buttonLeft: UInt16 = 0x110  // BTN_LEFT
        package static let buttonRight: UInt16 = 0x111  // BTN_RIGHT
        package static let buttonMiddle: UInt16 = 0x112  // BTN_MIDDLE

        /// Keys the machine acts on outside any session: SysRq, power,
        /// sleep, wake-up, screen lock, and suspend. A keyboard that can
        /// send them is a power button to logind and a SysRq keyboard to the
        /// kernel, whatever seat it is on.
        package static let systemKeys: Set<UInt16> = [99, 116, 142, 143, 152, 205]
        /// The keyboard keys a test types: every key code from Escape to
        /// 248, less `systemKeys`.
        package static let typingKeys: [UInt16] = (1...248).filter { !systemKeys.contains($0) }
    }

    private let descriptor: Int32
    /// The device's name, which starts with `namePrefix`.
    package let name: String
    /// The device's event node, as `/dev/input/eventN`.
    package let eventNode: String

    // linux/uinput.h and linux/input.h, which Glibc's module does not export.
    private static let setEventBit: UInt = 0x4004_5564  // UI_SET_EVBIT
    private static let setKeyBit: UInt = 0x4004_5565  // UI_SET_KEYBIT
    private static let setRelativeBit: UInt = 0x4004_5566  // UI_SET_RELBIT
    private static let setAbsoluteBit: UInt = 0x4004_5567  // UI_SET_ABSBIT
    private static let setPropertyBit: UInt = 0x4004_556e  // UI_SET_PROPBIT
    private static let absoluteSetup: UInt = 0x401c_5504  // UI_ABS_SETUP
    private static let deviceSetup: UInt = 0x405c_5503  // UI_DEV_SETUP
    private static let deviceCreate: UInt = 0x5501  // UI_DEV_CREATE
    private static let deviceDestroy: UInt = 0x5502  // UI_DEV_DESTROY
    private static let getSystemName: UInt = 0x8040_552c  // UI_GET_SYSNAME(64)
    private static let eventSync: UInt16 = 0  // EV_SYN
    private static let eventKey: UInt16 = 1  // EV_KEY
    private static let eventRelative: UInt16 = 2  // EV_REL
    private static let eventAbsolute: UInt16 = 3  // EV_ABS
    private static let relativeX: UInt16 = 0  // REL_X
    private static let relativeY: UInt16 = 1  // REL_Y
    private static let relativeWheel: UInt16 = 8  // REL_WHEEL
    private static let busVirtual: UInt16 = 0x06  // BUS_VIRTUAL

    /// A keyboard with `keys`, Linux evdev key codes, none of them
    /// `Code.systemKeys`. Nil without `/dev/uinput`, when the kernel refuses
    /// the device, or when udev puts it on a seat other than the one it is
    /// for. With `vt`, the device is on the machine's own seat for the
    /// session on that VT; otherwise it is on the test seat.
    package static func keyboard(
        keys: [UInt16] = Code.typingKeys, onVT vt: Int? = nil
    ) -> TestSeatInputDevice? {
        precondition(
            keys.allSatisfy { !Code.systemKeys.contains($0) },
            "a test keyboard never carries a key the machine acts on")
        return TestSeatInputDevice(
            name: (vt == nil ? namePrefix : ownSeatNamePrefix) + "keyboard", product: 1, keys: keys,
            relative: false, vt: vt)
    }

    /// A mouse: relative motion, a wheel, and left, right, and middle
    /// buttons. libinput treats a pointer without a middle button or wheel
    /// as another kind of device, holding a left press back.
    /// With `vt`, the pointer is on the machine's own seat for the session
    /// on that VT, as for `keyboard(keys:onVT:)`.
    package static func pointer(onVT vt: Int? = nil) -> TestSeatInputDevice? {
        TestSeatInputDevice(
            name: (vt == nil ? namePrefix : ownSeatNamePrefix) + "pointer", product: 2,
            keys: [Code.buttonLeft, Code.buttonRight, Code.buttonMiddle], relative: true, vt: vt)
    }

    /// What senses a finger or a pen, 100 by 70 mm.
    package enum Surface: UInt16 {
        /// A clickpad that follows two fingers.
        /// ``scroll(millimeters:over:)`` drags them.
        case touchpad = 3
        /// A touchscreen that follows two fingers, which a session maps onto
        /// a display. ``contact(_:)`` rests them on it.
        case touchscreen
        /// A pen display, whose pen has a tip that feels pressure.
        /// ``pen(at:pressure:)`` holds the pen over it.
        case pen
    }

    /// A device libinput reads as `surface`. With `vt`, it is on the
    /// machine's own seat for the session on that VT, as for
    /// `keyboard(keys:onVT:)`.
    package static func surface(_ surface: Surface, onVT vt: Int? = nil) -> TestSeatInputDevice? {
        let (keys, axes, properties): ([UInt16], [Axis], [Property]) =
            switch surface {
            case .touchpad:
                (
                    [Code.buttonLeft, Touch.toolFinger, Touch.touch, Touch.toolDoubleTap],
                    Touch.axes, [.pointer, .buttonpad]
                )
            case .touchscreen: ([Touch.touch], Touch.axes, [.direct])
            case .pen: ([Pen.tool, Touch.touch, Pen.button], Pen.axes, [.direct])
            }
        return TestSeatInputDevice(
            name: (vt == nil ? namePrefix : ownSeatNamePrefix) + "\(surface)",
            product: surface.rawValue, keys: keys, relative: false, axes: axes,
            properties: properties, vt: vt)
    }

    /// The pen's evdev codes and axes.
    private enum Pen {
        static let tool: UInt16 = 0x140  // BTN_TOOL_PEN
        static let button: UInt16 = 0x14b  // BTN_STYLUS
        static let pressure: UInt16 = 0x18  // ABS_PRESSURE
        static let maximumPressure: Int32 = 4096
        static let axes = [
            Axis(code: Touch.x, maximum: Touch.width, resolution: Touch.unitsPerMillimeter),
            Axis(code: Touch.y, maximum: Touch.height, resolution: Touch.unitsPerMillimeter),
            Axis(code: pressure, maximum: maximumPressure, resolution: 0),
        ]
    }

    /// What the kernel says a device with absolute axes is.
    private enum Property: Int32 {
        case pointer = 0  // INPUT_PROP_POINTER
        case direct = 1  // INPUT_PROP_DIRECT
        case buttonpad = 2  // INPUT_PROP_BUTTONPAD
    }

    /// The evdev codes and geometry of what fingers touch.
    private enum Touch {
        static let toolFinger: UInt16 = 0x145  // BTN_TOOL_FINGER
        static let touch: UInt16 = 0x14a  // BTN_TOUCH
        static let toolDoubleTap: UInt16 = 0x14d  // BTN_TOOL_DOUBLETAP
        static let x: UInt16 = 0x00  // ABS_X
        static let y: UInt16 = 0x01  // ABS_Y
        static let slot: UInt16 = 0x2f  // ABS_MT_SLOT
        static let slotX: UInt16 = 0x35  // ABS_MT_POSITION_X
        static let slotY: UInt16 = 0x36  // ABS_MT_POSITION_Y
        static let trackingID: UInt16 = 0x39  // ABS_MT_TRACKING_ID
        static let unitsPerMillimeter: Int32 = 40
        static let width: Int32 = 100 * unitsPerMillimeter
        static let height: Int32 = 70 * unitsPerMillimeter
        static let axes = [
            Axis(code: x, maximum: width, resolution: unitsPerMillimeter),
            Axis(code: y, maximum: height, resolution: unitsPerMillimeter),
            Axis(code: slot, maximum: 1, resolution: 0),
            Axis(code: slotX, maximum: width, resolution: unitsPerMillimeter),
            Axis(code: slotY, maximum: height, resolution: unitsPerMillimeter),
            Axis(code: trackingID, maximum: 65_535, resolution: 0),
        ]
    }

    /// An absolute axis from zero to `maximum`, in units per millimeter.
    private struct Axis {
        var code: UInt16
        var maximum: Int32
        var resolution: Int32
    }

    /// The VT whose session a device on the machine's own seat is for. The
    /// desktop on that seat reads the device once its own VT is in front, so
    /// the device sends nothing then.
    private let vt: Int?
    /// Whether the device removed itself because its VT was not in front.
    package private(set) var refused = false

    private init?(
        name: String, product: UInt16, keys: [UInt16], relative: Bool, axes: [Axis] = [],
        properties: [Property] = [], vt: Int?
    ) {
        let descriptor = unsafe open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        // struct uinput_setup: struct input_id (bustype, vendor, product,
        // version), char name[80], uint32_t ff_effects_max.
        var setup = [UInt8](repeating: 0, count: 92)
        setup.withUnsafeMutableBytes { bytes in
            unsafe bytes.storeBytes(of: Self.busVirtual, toByteOffset: 0, as: UInt16.self)
            unsafe bytes.storeBytes(of: 0x4e75, toByteOffset: 2, as: UInt16.self)
            unsafe bytes.storeBytes(of: product, toByteOffset: 4, as: UInt16.self)
            for (index, byte) in name.utf8.prefix(79).enumerated() {
                unsafe bytes[8 + index] = byte
            }
        }
        var created =
            ioctl(descriptor, Self.setEventBit, Int32(Self.eventKey)) == 0
            && keys.allSatisfy { ioctl(descriptor, Self.setKeyBit, Int32($0)) == 0 }
        if relative {
            created =
                created
                && ioctl(descriptor, Self.setEventBit, Int32(Self.eventRelative)) == 0
                && ioctl(descriptor, Self.setRelativeBit, Int32(Self.relativeX)) == 0
                && ioctl(descriptor, Self.setRelativeBit, Int32(Self.relativeY)) == 0
                && ioctl(descriptor, Self.setRelativeBit, Int32(Self.relativeWheel)) == 0
        }
        if !axes.isEmpty {
            created =
                created
                && ioctl(descriptor, Self.setEventBit, Int32(Self.eventAbsolute)) == 0
                && properties.allSatisfy {
                    ioctl(descriptor, Self.setPropertyBit, $0.rawValue) == 0
                }
        }
        for axis in axes {
            // struct uinput_abs_setup: __u16 code, then struct input_absinfo
            // (value, minimum, maximum, fuzz, flat, resolution).
            var range = [UInt8](repeating: 0, count: 28)
            created =
                created
                && ioctl(descriptor, Self.setAbsoluteBit, Int32(axis.code)) == 0
                && range.withUnsafeMutableBytes { bytes in
                    unsafe bytes.storeBytes(of: axis.code, toByteOffset: 0, as: UInt16.self)
                    unsafe bytes.storeBytes(of: axis.maximum, toByteOffset: 12, as: Int32.self)
                    unsafe bytes.storeBytes(of: axis.resolution, toByteOffset: 24, as: Int32.self)
                    return unsafe ioctl(descriptor, Self.absoluteSetup, bytes.baseAddress!) == 0
                }
        }
        created =
            created
            && setup.withUnsafeMutableBytes {
                unsafe ioctl(descriptor, Self.deviceSetup, $0.baseAddress!) == 0
            }
            && ioctl(descriptor, Self.deviceCreate) == 0
        var systemName = [UInt8](repeating: 0, count: 64)
        created =
            created
            && systemName.withUnsafeMutableBytes {
                unsafe ioctl(descriptor, Self.getSystemName, $0.baseAddress!) >= 0
            }
        guard created else {
            close(descriptor)
            return nil
        }
        let inputName = String(decoding: systemName.prefix { $0 != 0 }, as: UTF8.self)
        // A device for the test seat that udev left anywhere else would type
        // into the desktop: it is removed before it sends anything.
        let seat = name.hasPrefix(Self.ownSeatNamePrefix) ? "seat0" : TestSession.seat
        guard let event = Self.eventNode(ofInput: inputName),
            Self.awaitUdev(event, seat: seat)
        else {
            _ = ioctl(descriptor, Self.deviceDestroy)
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        self.name = name
        self.eventNode = event
        self.vt = vt
    }

    /// The names of this test seat's input devices that exist now.
    package static var existing: [String] {
        let classes = "/sys/class/input"
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: classes)) ?? []
        return entries.compactMap { entry in
            guard entry.hasPrefix("input"),
                let name = try? String(contentsOfFile: "\(classes)/\(entry)/name", encoding: .utf8)
            else { return nil }
            let trimmed = name.trimmingSuffix("\n")
            return trimmed.hasPrefix(namePrefix) || trimmed.hasPrefix(ownSeatNamePrefix)
                ? trimmed : nil
        }
    }

    private var removed = false

    /// Remove the device from the kernel. Idempotent; the device sends
    /// nothing afterwards.
    package func remove() {
        guard !removed else { return }
        removed = true
        _ = Self.destroy(descriptor)
    }

    private static func destroy(_ descriptor: Int32) -> Bool {
        let destroyed = ioctl(descriptor, deviceDestroy) == 0
        close(descriptor)
        return destroyed
    }

    /// Transfer the descriptor to one worker so UI_DEV_DESTROY cannot
    /// block the client driving a presentation. Join before leaving the VT.
    package func removeDuringPresentation(
        after delay: Duration, now: @escaping @Sendable () -> UInt64
    ) -> Task<(start: UInt64, end: UInt64, destroyed: Bool), Never> {
        precondition(!removed)
        removed = true
        return Task.detached { [descriptor] in
            try? await Task.sleep(for: delay)
            let start = now()
            let destroyed = Self.destroy(descriptor)
            return (start, now(), destroyed)
        }
    }

    deinit {
        remove()
    }

    /// Press and release `key`, an evdev key code, as one key stroke.
    package func strike(_ key: UInt16) {
        press(key)
        release(key)
    }

    /// Press `key` or button, an evdev code.
    package func press(_ key: UInt16) {
        emit(type: Self.eventKey, code: key, value: 1)
        emit(type: Self.eventSync, code: 0, value: 0)
    }

    /// Release `key` or button, an evdev code.
    package func release(_ key: UInt16) {
        emit(type: Self.eventKey, code: key, value: 0)
        emit(type: Self.eventSync, code: 0, value: 0)
    }

    /// Move a pointer by `dx`, `dy` device units, as one motion.
    package func move(dx: Int32, dy: Int32) {
        emit(type: Self.eventRelative, code: Self.relativeX, value: dx)
        emit(type: Self.eventRelative, code: Self.relativeY, value: dy)
        emit(type: Self.eventSync, code: 0, value: 0)
    }

    /// Turn a mouse's wheel by `notches`, down a page or up when negative, as
    /// fast as a finger does.
    nonisolated(nonsending) package func turnWheel(notches: Int32) async throws {
        for _ in 0..<abs(notches) {
            emit(type: Self.eventRelative, code: Self.relativeWheel, value: -notches.signum())
            emit(type: Self.eventSync, code: 0, value: 0)
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    /// Where the two fingers lie on the touchpad, from its top.
    private var fingers: Int32?

    /// Drag two fingers up the touchpad by `millimeters`, or down when
    /// negative, at a constant speed over `duration`, then lift them. The
    /// travel must fit the pad. Returns the longest time that passed between
    /// two reports.
    @discardableResult
    nonisolated(nonsending) package func scroll(
        millimeters: Double, over duration: Duration
    ) async throws -> Duration {
        touch(at: 35 + millimeters / 2)
        let pause = try await drag(millimeters: millimeters, over: duration)
        lift()
        return pause
    }

    /// Rest two fingers on the touchpad, `millimeters` from its top.
    package func touch(at millimeters: Double) {
        report(fingersAt: Int32((millimeters * Double(Touch.unitsPerMillimeter)).rounded()))
    }

    /// Drag the resting fingers up by `millimeters` at a constant speed over
    /// `duration`, and leave them there. Reports come every 8 ms, as from a
    /// 125 Hz touchpad, each at its own time from the first, so a late one
    /// never slows the drag. Returns the longest time that passed between two
    /// reports: fingers that paused before they lift do not flick.
    @discardableResult
    nonisolated(nonsending) package func drag(
        millimeters: Double, over duration: Duration
    ) async throws -> Duration {
        guard let start = fingers else { preconditionFailure("no fingers on the touchpad") }
        let travel = Int32((millimeters * Double(Touch.unitsPerMillimeter)).rounded())
        let interval = Duration.milliseconds(8)
        let steps = max(1, Int((duration / interval).rounded()))
        let began = ContinuousClock.now
        var last = began
        var pause = Duration.zero
        for step in 1...steps {
            try await Task.sleep(until: began + interval * step, clock: .continuous)
            report(
                fingersAt: start
                    - Int32((Double(travel) * Double(step) / Double(steps)).rounded()))
            let now = ContinuousClock.now
            pause = max(pause, now - last)
            last = now
        }
        return pause
    }

    /// Lift the fingers.
    package func lift() {
        fingers = nil
        contact([])
    }

    private func report(fingersAt y: Int32) {
        fingers = y
        let height = Double(y) / Double(Touch.height)
        contact([SIMD2(0.4, height), SIMD2(0.6, height)])
    }

    /// How many fingers rest on the touchpad or touchscreen, in slots from
    /// zero.
    private var contacts = 0

    /// Rest up to two fingers at `points`, each a fraction of the width and
    /// height, and lift the others.
    package func contact(_ points: [SIMD2<Double>]) {
        precondition(
            points.count <= 2
                && points.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) },
            "the fingers leave the device")
        let places = points.map {
            (
                x: Int32(($0.x * Double(Touch.width)).rounded()),
                y: Int32(($0.y * Double(Touch.height)).rounded())
            )
        }
        for (finger, place) in places.enumerated() {
            emit(type: Self.eventAbsolute, code: Touch.slot, value: Int32(finger))
            if finger >= contacts {
                emit(type: Self.eventAbsolute, code: Touch.trackingID, value: Int32(finger) + 1)
            }
            emit(type: Self.eventAbsolute, code: Touch.slotX, value: place.x)
            emit(type: Self.eventAbsolute, code: Touch.slotY, value: place.y)
        }
        for finger in places.count..<max(places.count, contacts) {
            emit(type: Self.eventAbsolute, code: Touch.slot, value: Int32(finger))
            emit(type: Self.eventAbsolute, code: Touch.trackingID, value: -1)
        }
        if let place = places.first {
            emit(type: Self.eventAbsolute, code: Touch.x, value: place.x)
            emit(type: Self.eventAbsolute, code: Touch.y, value: place.y)
        }
        // The kernel drops a key a device does not have, so a touchscreen
        // reports only the touch.
        emit(type: Self.eventKey, code: Touch.touch, value: places.isEmpty ? 0 : 1)
        emit(type: Self.eventKey, code: Touch.toolFinger, value: places.count == 1 ? 1 : 0)
        emit(type: Self.eventKey, code: Touch.toolDoubleTap, value: places.count == 2 ? 1 : 0)
        emit(type: Self.eventSync, code: 0, value: 0)
        contacts = places.count
    }

    /// Move two fingers across the middle of the touchpad or touchscreen, the
    /// distance between them going from one fraction of the width to another,
    /// then lift them.
    nonisolated(nonsending) package func pinch(
        from start: Double, to end: Double, over duration: Duration
    ) async throws {
        let interval = Duration.milliseconds(8)
        let steps = max(1, Int((duration / interval).rounded()))
        let began = ContinuousClock.now
        for step in 0...steps {
            try await Task.sleep(until: began + interval * step, clock: .continuous)
            let half = (start + (end - start) * Double(step) / Double(steps)) / 2
            contact([SIMD2(0.5 - half, 0.5), SIMD2(0.5 + half, 0.5)])
        }
        lift()
    }

    /// Hold the pen over the point `place`, a fraction of the width and
    /// height, its tip pressed by a fraction of what it can feel, or not
    /// touching with none. Without a place, take the pen away.
    package func pen(at place: SIMD2<Double>?, pressure: Double = 0) {
        if let place {
            emit(
                type: Self.eventAbsolute, code: Touch.x,
                value: Int32((place.x * Double(Touch.width)).rounded()))
            emit(
                type: Self.eventAbsolute, code: Touch.y,
                value: Int32((place.y * Double(Touch.height)).rounded()))
        }
        let pressed = place == nil ? 0 : pressure
        emit(
            type: Self.eventAbsolute, code: Pen.pressure,
            value: Int32((pressed * Double(Pen.maximumPressure)).rounded()))
        emit(type: Self.eventKey, code: Pen.tool, value: place == nil ? 0 : 1)
        emit(type: Self.eventKey, code: Touch.touch, value: pressed > 0 ? 1 : 0)
        emit(type: Self.eventSync, code: 0, value: 0)
    }

    /// Write one `struct input_event`: a 16-byte time the kernel fills in,
    /// then type, code, and value.
    private func emit(type: UInt16, code: UInt16, value: Int32) {
        guard !removed else { return }
        if let vt, Self.activeVT() != vt {
            // Another session, likely the desktop, is in front: whatever
            // this device sends would reach it.
            refused = true
            remove()
            FileHandle.standardError.write(
                Data("\(name): VT \(vt) is not in front; removed without sending\n".utf8))
            return
        }
        var event = [UInt8](repeating: 0, count: 24)
        event.withUnsafeMutableBytes { bytes in
            unsafe bytes.storeBytes(of: type, toByteOffset: 16, as: UInt16.self)
            unsafe bytes.storeBytes(of: code, toByteOffset: 18, as: UInt16.self)
            unsafe bytes.storeBytes(of: value, toByteOffset: 20, as: Int32.self)
            _ = unsafe write(descriptor, bytes.baseAddress, bytes.count)
        }
    }

    /// Wait until udev has recorded `node`: its rules ran, so the node has
    /// its seat and permissions. A process reading udev's database, as
    /// libinput does when it starts, then finds the device; one in a network
    /// namespace of its own, as a sandboxed test lane is, hears no udev
    /// announcements of devices added later.
    /// The VT in front, from the kernel's console; nil when it names none.
    private static func activeVT() -> Int? {
        guard
            let active = try? String(contentsOfFile: "/sys/class/tty/tty0/active", encoding: .utf8),
            active.hasPrefix("tty")
        else { return nil }
        return Int(String(active.dropFirst(3)).trimmingSuffix("\n"))
    }

    /// Whether udev recorded the device at `node` on `seat` within five
    /// seconds.
    private static func awaitUdev(_ node: String, seat: String) -> Bool {
        for _ in 0..<500 {
            if let recorded = udevSeat(ofDeviceNode: node) { return recorded == seat }
            usleep(10_000)
        }
        return false
    }

    /// The event node of input device `input` (`inputN`), once the kernel made it.
    private static func eventNode(ofInput input: String) -> String? {
        let directory = "/sys/devices/virtual/input/\(input)"
        for _ in 0..<200 {
            if let entries = unsafe opendir(directory) {
                defer { unsafe closedir(entries) }
                while let entry = unsafe readdir(entries) {
                    let name = unsafe withUnsafeBytes(of: entry.pointee.d_name) {
                        unsafe String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
                    }
                    if name.hasPrefix("event") { return "/dev/input/\(name)" }
                }
            }
            usleep(10_000)
        }
        return nil
    }
}

/// The seat udev assigns the device at `node` to, from udev's database:
/// `seat0` when it names none, and nil before udev recorded the device.
package func udevSeat(ofDeviceNode node: String) -> String? {
    var status = stat()
    guard unsafe stat(node, &status) == 0 else { return nil }
    let kind = status.st_mode & S_IFMT == S_IFCHR ? "c" : "b"
    // glibc's dev_t encoding; its major() and minor() are macros.
    let device = UInt64(status.st_rdev)
    let major = (device >> 8) & 0xfff | (device >> 32) & ~0xfff
    let minor = device & 0xff | (device >> 12) & ~0xff
    let record = "/run/udev/data/\(kind)\(major):\(minor)"
    guard let file = unsafe fopen(record, "r") else { return nil }
    defer { unsafe fclose(file) }
    var line = [CChar](repeating: 0, count: 512)
    while unsafe fgets(&line, Int32(line.count), file) != nil {
        let text = String(
            decoding: line.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self
        )
        .trimmingSuffix("\n")
        if text.hasPrefix("E:ID_SEAT=") { return String(text.dropFirst("E:ID_SEAT=".count)) }
    }
    return "seat0"
}

extension String {
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
