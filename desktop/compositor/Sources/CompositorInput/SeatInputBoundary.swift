/// The seat's account of every device it takes input from, physical or
/// virtual: which keys, buttons and touches each one holds. A key or button
/// is down on the seat while any device holds it, so only the first press and
/// the last release reach clients. A device that goes away releases what it
/// held, and a record from a device the seat does not know is stale.
@MainActor
package final class SeatInputBoundary {
    private struct Device {
        var capabilities: InputDeviceCapabilities
        var keys: Set<UInt32> = []
        var buttons: Set<UInt32> = []
        var touches: Set<Int32> = []
    }

    /// What the seat no longer holds once a device is gone.
    package struct Release: Equatable {
        /// Keys no other device holds, in ascending order.
        package var keys: [UInt32] = []
        /// Buttons no other device holds, in ascending order.
        package var buttons: [UInt32] = []
        /// Whether the device had touches down.
        package var touches = false
    }

    private var devices: [InputDeviceID: Device] = [:]
    private var keyHolders: [UInt32: Int] = [:]
    private var buttonHolders: [UInt32: Int] = [:]
    private var lastVirtual: UInt64 = 0

    package init() {}

    package func knows(_ device: InputDeviceID) -> Bool { devices[device] != nil }

    /// What the seat's devices can do together.
    package var capabilities: InputDeviceCapabilities {
        devices.values.reduce(into: []) { $0.formUnion($1.capabilities) }
    }

    /// Add a device its source numbered.
    package func add(_ device: InputDeviceID, capabilities: InputDeviceCapabilities) {
        precondition(!device.isVirtual, "a source numbered a virtual input device")
        precondition(devices[device] == nil, "input device \(device.rawValue) added twice")
        devices[device] = Device(capabilities: capabilities)
    }

    /// Add a device a client drives, numbered apart from every source's. It
    /// adds no capability: the seat advertises what its hardware can do.
    package func addVirtual() -> InputDeviceID {
        lastVirtual += 1
        let device = InputDeviceID(rawValue: InputDeviceID.virtualBit | lastVirtual)
        devices[device] = Device(capabilities: [])
        return device
    }

    /// Record a device's key press or release. Returns whether the seat's
    /// key changed: the first device to press it, or the last to release it.
    package func key(_ code: UInt32, pressed: Bool, from device: InputDeviceID) -> Bool {
        guard var held = devices[device] else { return false }
        let changed = Self.hold(
            code, pressed: pressed, in: &held.keys, holders: &keyHolders)
        devices[device] = held
        return changed
    }

    /// Record a device's button press or release, as `key` does keys.
    package func button(_ code: UInt32, pressed: Bool, from device: InputDeviceID) -> Bool {
        guard var held = devices[device] else { return false }
        let changed = Self.hold(
            code, pressed: pressed, in: &held.buttons, holders: &buttonHolders)
        devices[device] = held
        return changed
    }

    /// Record a touch beginning or ending in `slot`, a slot of the seat.
    package func touch(_ slot: Int32, down: Bool, from device: InputDeviceID) {
        if down {
            devices[device]?.touches.insert(slot)
        } else {
            devices[device]?.touches.remove(slot)
        }
    }

    /// Record a device cancelling its touches.
    package func touchesCancelled(from device: InputDeviceID) {
        devices[device]?.touches.removeAll()
    }

    /// Forget a device. Returns what the seat no longer holds because of it,
    /// or nil for a device the seat does not know.
    package func remove(_ device: InputDeviceID) -> Release? {
        guard let held = devices.removeValue(forKey: device) else { return nil }
        var release = Release(touches: !held.touches.isEmpty)
        for key in held.keys.sorted() where Self.drop(key, from: &keyHolders) {
            release.keys.append(key)
        }
        for button in held.buttons.sorted() where Self.drop(button, from: &buttonHolders) {
            release.buttons.append(button)
        }
        return release
    }

    /// Forget every device a source numbered, and what every device held:
    /// the session pauses or resumes and the seat resets its own state. A
    /// source's records from before are stale; a virtual device stays, and
    /// its release of a key it held before is no transition.
    package func forgetSourceDevices() {
        devices = devices.filter { $0.key.isVirtual }.mapValues {
            Device(capabilities: $0.capabilities)
        }
        keyHolders.removeAll()
        buttonHolders.removeAll()
    }

    private static func hold(
        _ code: UInt32, pressed: Bool, in held: inout Set<UInt32>, holders: inout [UInt32: Int]
    ) -> Bool {
        if pressed {
            guard held.insert(code).inserted else { return false }
            holders[code, default: 0] += 1
            return holders[code] == 1
        }
        guard held.remove(code) != nil else { return false }
        return drop(code, from: &holders)
    }

    /// Take one holder away; returns whether none remains.
    private static func drop(_ code: UInt32, from holders: inout [UInt32: Int]) -> Bool {
        guard let count = holders[code] else { return false }
        if count > 1 {
            holders[code] = count - 1
            return false
        }
        holders.removeValue(forKey: code)
        return true
    }
}
