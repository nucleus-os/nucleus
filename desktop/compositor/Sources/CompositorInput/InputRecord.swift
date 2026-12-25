// The records an input source hands the seat: owned values, numbered in
// the order the source read them. No native pointer outlives acquisition.

import CompositorServerTypes

/// An input device as its source numbers it. A source never reuses a
/// number, so a device removed and added again, as every device is when the
/// session resumes, is a new device, and the seat recognizes a record from
/// before as stale.
package struct InputDeviceID: Hashable, Comparable, Sendable {
    package let rawValue: UInt64

    package init(rawValue: UInt64) {
        precondition(rawValue != 0, "zero is not a valid input-device identity")
        self.rawValue = rawValue
    }

    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Set in a virtual device's number, which no source reaches.
    static let virtualBit: UInt64 = 1 << 63

    /// Whether a client drives the device, through a virtual-input protocol.
    package var isVirtual: Bool { rawValue & Self.virtualBit != 0 }

    var gestureDevice: NormalizedGestureDeviceID { NormalizedGestureDeviceID(rawValue: rawValue) }
    var tabletDevice: TabletDeviceID { TabletDeviceID(rawValue: rawValue) }
}

/// What a device can do, as it reports when added.
package struct InputDeviceCapabilities: OptionSet, Hashable, Sendable {
    package let rawValue: UInt8

    package init(rawValue: UInt8) { self.rawValue = rawValue }

    package static let pointer = Self(rawValue: 1 << 0)
    package static let keyboard = Self(rawValue: 1 << 1)
    package static let touch = Self(rawValue: 1 << 2)
    package static let tabletTool = Self(rawValue: 1 << 3)
    package static let tabletPad = Self(rawValue: 1 << 4)
}

/// A device as its source adds it.
package struct InputDeviceInventory: Equatable, Sendable {
    package var name: String
    package var capabilities: InputDeviceCapabilities
    /// The tablet, for a device with a tablet tool or pad.
    package var tablet: TabletDeviceDescriptor?
    /// The pad's controls, for a device with a tablet pad.
    package var pad: TabletPadDescriptor?
    /// The connector of the display a touchscreen covers, where udev says.
    package var output: String?

    package init(
        name: String, capabilities: InputDeviceCapabilities,
        tablet: TabletDeviceDescriptor? = nil, pad: TabletPadDescriptor? = nil,
        output: String? = nil
    ) {
        self.output = output
        self.name = name
        self.capabilities = capabilities
        self.tablet = tablet
        self.pad = pad
    }
}

/// One axis of a scroll as the device reports it.
package struct ScrollAxisSample: Equatable, Sendable {
    /// The scroll distance in the device's units.
    package var value: Double
    /// A wheel's distance in 120ths of a notch; zero for other sources.
    package var value120: Int32

    package init(value: Double, value120: Int32) {
        self.value = value
        self.value120 = value120
    }
}

/// A scroll as the device reports it.
package struct ScrollSample: Equatable, Sendable {
    package enum Source: UInt64, Equatable, Sendable {
        case wheel = 0
        case finger = 1
        case continuous = 2
    }

    package var source: Source
    package var vertical: ScrollAxisSample?
    package var horizontal: ScrollAxisSample?

    package init(source: Source, vertical: ScrollAxisSample?, horizontal: ScrollAxisSample?) {
        self.source = source
        self.vertical = vertical
        self.horizontal = horizontal
    }
}

/// An event a device reported, in its own terms: relative motion before any
/// output's scale, and absolute positions as fractions of the device's
/// extent. Interpreting it against the pointer, the layout and focus is the
/// seat's.
package enum AcquiredInputEvent: Equatable, Sendable {
    case added(InputDeviceInventory)
    case removed
    case key(code: UInt32, pressed: Bool)
    case motion(dx: Double, dy: Double, unacceleratedDx: Double, unacceleratedDy: Double)
    case button(code: UInt32, pressed: Bool)
    case scroll(ScrollSample)
    case touchDown(slot: Int32, x: Double, y: Double)
    case touchMotion(slot: Int32, x: Double, y: Double)
    case touchUp(slot: Int32)
    case touchCancel
    case touchFrame
    case gesture(GestureInputSample)
    case tablet(TabletInputSample)
    /// A lid switch closed or opened. libinput reports a lid closed when its
    /// device arrives, and nothing for one open.
    case lid(closed: Bool)

    /// Whether the event begins, ends or changes a state the seat holds: a
    /// press or release, a device's arrival or removal, a touch, gesture or
    /// tool beginning or ending. Motion and axis updates are not.
    package var isTransition: Bool {
        switch self {
        case .motion, .scroll, .touchMotion:
            return false
        case .gesture(let sample):
            switch sample {
            case .swipeUpdated, .pinchUpdated: return false
            case .began, .ended: return true
            }
        case .tablet(let sample):
            switch sample {
            case .axes, .padRing, .padStrip, .padDial: return false
            case .proximity, .tip, .toolButton, .padButton: return true
            }
        case .added, .removed, .key, .button, .touchDown, .touchUp, .touchCancel, .touchFrame,
            .lid:
            return true
        }
    }
}

/// One event an input source acquired.
package struct AcquiredInput: Equatable, Sendable {
    /// The source's count of the records it produced; each is one more than
    /// the one before.
    package var sequence: UInt64
    package var device: InputDeviceID
    /// When the device reported the event, on `CLOCK_MONOTONIC`.
    package var timestampNs: UInt64
    package var event: AcquiredInputEvent

    package init(
        sequence: UInt64, device: InputDeviceID, timestampNs: UInt64, event: AcquiredInputEvent
    ) {
        self.sequence = sequence
        self.device = device
        self.timestampNs = timestampNs
        self.event = event
    }
}
