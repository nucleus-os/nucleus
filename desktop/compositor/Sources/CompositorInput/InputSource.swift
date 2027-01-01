// InputSource — acquires the seat's libinput events as owned records. It
// owns the libinput context, numbers each device, tablet tool and device
// group it meets, and holds a reference to each while it lives, so no native
// pointer leaves it and none is reused under a number. It reads no more than
// the seat's queue admits; libinput holds the rest.

import CompositorInputC
import Glibc
import BitmeadowConfig
import BitmeadowDiagnostics

@MainActor
@safe final class InputSource {
    /// A device libinput added, retained until it removes it.
    @safe private struct Device {
        let id: InputDeviceID
        /// Retained with `libinput_device_ref`.
        let native: OpaquePointer
        /// The address of its device group, a key of `groups`.
        let group: UInt
    }

    /// A device group, retained while a device in it lives.
    @safe private struct Group {
        let number: UInt64
        /// Retained with `libinput_device_group_ref`.
        let native: OpaquePointer
        var devices: Int
    }

    /// A tablet tool, retained until the device it was last seen on goes.
    @safe private struct Tool {
        let id: TabletToolID
        /// Retained with `libinput_tablet_tool_ref`.
        let native: OpaquePointer
        var device: InputDeviceID
    }

    private let backend: LibinputBackend
    private var configuration: InputConfig
    // Keyed by native address, which a retained object cannot give up.
    private var devices: [UInt: Device] = [:]
    private var groups: [UInt: Group] = [:]
    private var tools: [UInt: Tool] = [:]
    private var lastDevice: UInt64 = 0
    private var lastGroup: UInt64 = 0
    private var lastTool: UInt64 = 0
    private var lastSequence: UInt64 = 0

    init(backend: LibinputBackend, configuration: InputConfig) {
        self.backend = backend
        self.configuration = configuration
    }

    isolated deinit {
        for tool in tools.values { _ = unsafe libinput_tablet_tool_unref(tool.native) }
        for device in devices.values { _ = unsafe libinput_device_unref(device.native) }
        for group in groups.values { _ = unsafe libinput_device_group_unref(group.native) }
    }

    var fileDescriptor: Int32 { backend.fd }

    /// Read what the devices reported into libinput's queue.
    func read() { backend.dispatch() }

    func suspend() { backend.suspend() }
    func resume() { backend.resume() }

    /// Whether libinput holds events the source has not acquired.
    var holdsEvents: Bool { backend.nextEventType != LIBINPUT_EVENT_NONE }

    /// Apply `configuration` to every device, and to each device added later.
    func configure(_ configuration: InputConfig) {
        self.configuration = configuration
        for device in devices.values {
            unsafe InputDeviceConfiguration.apply(configuration, to: device.native)
        }
    }

    /// Acquire events into `queue` until libinput holds none or the next does
    /// not fit. Events of a kind the seat does not take are consumed.
    func acquire(into queue: inout InputRecordQueue) {
        while true {
            let type = backend.nextEventType
            guard type != LIBINPUT_EVENT_NONE,
                queue.admits(transition: Self.isTransition(type)),
                let event = unsafe backend.nextEvent()
            else { return }
            if let record = unsafe acquire(event) { queue.append(record) }
            unsafe libinput_event_destroy(event)
        }
    }

    @unsafe private func acquire(_ event: OpaquePointer) -> AcquiredInput? {
        guard let native = unsafe libinput_event_get_device(event) else { return nil }
        let address = unsafe UInt(bitPattern: UnsafeRawPointer(native))
        let type = unsafe libinput_event_get_type(event)
        if type == LIBINPUT_EVENT_DEVICE_ADDED {
            return unsafe add(native, at: address)
        }
        guard let device = devices[address] else { return nil }
        if type == LIBINPUT_EVENT_DEVICE_REMOVED {
            remove(device, at: address)
            return record(device.id, timestampNs: Self.nowNanoseconds(), .removed)
        }
        if let (acquired, timeUsec) = unsafe InputEventNormalize.acquire(event) {
            return record(device.id, timestampNs: timeUsec &* 1_000, acquired)
        }
        if let sample = unsafe InputGestureNormalize.translate(
            event, deviceID: device.id.gestureDevice)
        {
            return record(device.id, timestampNs: sample.timestampNs, .gesture(sample))
        }
        if let sample = unsafe InputTabletNormalize.translate(
            event, deviceID: device.id.tabletDevice,
            toolID: { unsafe self.tool($0, on: device.id) })
        {
            return record(device.id, timestampNs: sample.timestampNs, .tablet(sample))
        }
        if type == LIBINPUT_EVENT_SWITCH_TOGGLE,
            let toggle = unsafe libinput_event_get_switch_event(event),
            unsafe libinput_event_switch_get_switch(toggle) == LIBINPUT_SWITCH_LID
        {
            let closed = unsafe libinput_event_switch_get_switch_state(toggle)
            return record(
                device.id, timestampNs: unsafe libinput_event_switch_get_time_usec(toggle) &* 1_000,
                .lid(closed: closed == LIBINPUT_SWITCH_STATE_ON))
        }
        return nil
    }

    private func record(
        _ device: InputDeviceID, timestampNs: UInt64, _ event: AcquiredInputEvent
    ) -> AcquiredInput {
        lastSequence += 1
        return AcquiredInput(
            sequence: lastSequence, device: device, timestampNs: timestampNs, event: event)
    }

    @unsafe private func add(_ native: OpaquePointer, at address: UInt) -> AcquiredInput {
        // Configure before the device is announced, so its first event is
        // already produced under the user's settings.
        unsafe InputDeviceConfiguration.apply(configuration, to: native)
        _ = unsafe libinput_device_ref(native)
        lastDevice += 1
        let id = InputDeviceID(rawValue: lastDevice)
        let groupNumber: UInt64
        let groupAddress: UInt
        if let group = unsafe libinput_device_get_device_group(native) {
            groupAddress = unsafe UInt(bitPattern: UnsafeRawPointer(group))
            if var known = groups[groupAddress] {
                known.devices += 1
                groups[groupAddress] = known
                groupNumber = known.number
            } else {
                lastGroup += 1
                _ = unsafe libinput_device_group_ref(group)
                unsafe groups[groupAddress] = Group(number: lastGroup, native: group, devices: 1)
                groupNumber = lastGroup
            }
        } else {
            // A device outside any group is a group of its own.
            lastGroup += 1
            groupAddress = 0
            groupNumber = lastGroup
        }
        unsafe devices[address] = Device(id: id, native: native, group: groupAddress)

        func has(_ capability: libinput_device_capability) -> Bool {
            unsafe libinput_device_has_capability(native, capability) != 0
        }
        var capabilities: InputDeviceCapabilities = []
        if has(LIBINPUT_DEVICE_CAP_POINTER) { capabilities.insert(.pointer) }
        if has(LIBINPUT_DEVICE_CAP_KEYBOARD) { capabilities.insert(.keyboard) }
        if has(LIBINPUT_DEVICE_CAP_TOUCH) { capabilities.insert(.touch) }
        if has(LIBINPUT_DEVICE_CAP_TABLET_TOOL) { capabilities.insert(.tabletTool) }
        if has(LIBINPUT_DEVICE_CAP_TABLET_PAD) { capabilities.insert(.tabletPad) }
        var inventory = InputDeviceInventory(
            name: unsafe String(cString: libinput_device_get_name(native)),
            capabilities: capabilities)
        if capabilities.contains(.touch) {
            inventory.output = unsafe libinput_device_get_output_name(native).map {
                unsafe String(cString: $0)
            }
        }
        if !capabilities.isDisjoint(with: [.tabletTool, .tabletPad]) {
            let tablet = unsafe InputTabletNormalize.deviceDescriptor(
                native, id: id.tabletDevice, groupID: groupNumber)
            inventory.tablet = tablet
            if capabilities.contains(.tabletPad) {
                inventory.pad = unsafe InputTabletNormalize.padDescriptor(
                    native, descriptor: tablet)
            }
        }
        return record(id, timestampNs: Self.nowNanoseconds(), .added(inventory))
    }

    private func remove(_ device: Device, at address: UInt) {
        devices.removeValue(forKey: address)
        for (toolAddress, tool) in tools where tool.device == device.id {
            tools.removeValue(forKey: toolAddress)
            _ = unsafe libinput_tablet_tool_unref(tool.native)
        }
        if var group = groups[device.group] {
            group.devices -= 1
            if group.devices == 0 {
                groups.removeValue(forKey: device.group)
                _ = unsafe libinput_device_group_unref(group.native)
            } else {
                groups[device.group] = group
            }
        }
        _ = unsafe libinput_device_unref(device.native)
    }

    /// The number of a tablet tool, seen now on `device`.
    @unsafe private func tool(_ native: OpaquePointer, on device: InputDeviceID) -> TabletToolID {
        let address = unsafe UInt(bitPattern: UnsafeRawPointer(native))
        if var known = tools[address] {
            known.device = device
            tools[address] = known
            return known.id
        }
        lastTool += 1
        _ = unsafe libinput_tablet_tool_ref(native)
        let id = TabletToolID(rawValue: lastTool)
        unsafe tools[address] = Tool(id: id, native: native, device: device)
        return id
    }

    /// Whether libinput's event of `type` is a transition, as
    /// `AcquiredInputEvent.isTransition` classifies the record it becomes.
    private static func isTransition(_ type: libinput_event_type) -> Bool {
        switch type {
        case LIBINPUT_EVENT_POINTER_MOTION,
            LIBINPUT_EVENT_POINTER_MOTION_ABSOLUTE,
            LIBINPUT_EVENT_POINTER_SCROLL_WHEEL,
            LIBINPUT_EVENT_POINTER_SCROLL_FINGER,
            LIBINPUT_EVENT_POINTER_SCROLL_CONTINUOUS,
            LIBINPUT_EVENT_TOUCH_MOTION,
            LIBINPUT_EVENT_GESTURE_SWIPE_UPDATE,
            LIBINPUT_EVENT_GESTURE_PINCH_UPDATE,
            LIBINPUT_EVENT_TABLET_TOOL_AXIS,
            LIBINPUT_EVENT_TABLET_PAD_RING,
            LIBINPUT_EVENT_TABLET_PAD_STRIP:
            return false
        default:
            return true
        }
    }

    private static func nowNanoseconds() -> UInt64 {
        var now = timespec()
        unsafe clock_gettime(CLOCK_MONOTONIC, &now)
        return UInt64(now.tv_sec) &* 1_000_000_000 &+ UInt64(now.tv_nsec)
    }
}
