import CompositorInputC

package struct TabletDeviceID: Hashable, Comparable, Sendable {
    package let rawValue: UInt64

    package init(rawValue: UInt64) {
        precondition(rawValue != 0, "zero is not a valid tablet-device identity")
        self.rawValue = rawValue
    }

    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

package struct TabletToolID: Hashable, Comparable, Sendable {
    package let rawValue: UInt64

    package init(rawValue: UInt64) {
        precondition(rawValue != 0, "zero is not a valid tablet-tool identity")
        self.rawValue = rawValue
    }

    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

package struct TabletDeviceDescriptor: Equatable, Sendable {
    package let id: TabletDeviceID
    package let groupID: UInt64
    package let name: String
    package let vendorID: UInt32
    package let productID: UInt32
    package let path: String

    package init(
        id: TabletDeviceID, groupID: UInt64, name: String, vendorID: UInt32, productID: UInt32,
        path: String
    ) {
        self.id = id
        self.groupID = groupID
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.path = path
    }
}

package enum TabletToolKind: Equatable, Sendable {
    case pen
    case eraser
    case brush
    case pencil
    case airbrush
    case finger
    case mouse
    case lens
}

package struct TabletToolCapabilities: OptionSet, Equatable, Sendable {
    package let rawValue: UInt8

    package init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    package static let pressure = Self(rawValue: 1 << 0)
    package static let distance = Self(rawValue: 1 << 1)
    package static let tilt = Self(rawValue: 1 << 2)
    package static let rotation = Self(rawValue: 1 << 3)
    package static let slider = Self(rawValue: 1 << 4)
    package static let wheel = Self(rawValue: 1 << 5)
}

package struct TabletToolDescriptor: Equatable, Sendable {
    package let id: TabletToolID
    package let kind: TabletToolKind
    package let serial: UInt64
    package let hardwareID: UInt64
    package let capabilities: TabletToolCapabilities

    package init(
        id: TabletToolID, kind: TabletToolKind, serial: UInt64, hardwareID: UInt64,
        capabilities: TabletToolCapabilities
    ) {
        self.id = id
        self.kind = kind
        self.serial = serial
        self.hardwareID = hardwareID
        self.capabilities = capabilities
    }
}

package struct TabletAxes: Equatable, Sendable {
    package var x: Double?
    package var y: Double?
    package var pressure: Double?
    package var distance: Double?
    package var tiltX: Double?
    package var tiltY: Double?
    package var rotationDegrees: Double?
    package var slider: Double?
    package var wheelDegrees: Double?
    package var wheelClicks: Int32?

    package init(
        x: Double? = nil, y: Double? = nil, pressure: Double? = nil, distance: Double? = nil,
        tiltX: Double? = nil, tiltY: Double? = nil, rotationDegrees: Double? = nil,
        slider: Double? = nil, wheelDegrees: Double? = nil, wheelClicks: Int32? = nil
    ) {
        self.x = x
        self.y = y
        self.pressure = pressure
        self.distance = distance
        self.tiltX = tiltX
        self.tiltY = tiltY
        self.rotationDegrees = rotationDegrees
        self.slider = slider
        self.wheelDegrees = wheelDegrees
        self.wheelClicks = wheelClicks
    }

    var isFinite: Bool {
        [x, y, pressure, distance, tiltX, tiltY, rotationDegrees, slider, wheelDegrees]
            .compactMap { $0 }
            .allSatisfy(\.isFinite)
    }
}

package struct TabletPadGroupDescriptor: Equatable, Sendable {
    package let index: UInt32
    package let modeCount: UInt32
    package let buttons: [UInt32]
    package let rings: [UInt32]
    package let strips: [UInt32]
    package let dials: [UInt32]
}

package struct TabletPadDescriptor: Equatable, Sendable {
    package let device: TabletDeviceDescriptor
    package let buttonCount: UInt32
    package let ringCount: UInt32
    package let stripCount: UInt32
    package let dialCount: UInt32
    package let groups: [TabletPadGroupDescriptor]
}

package enum TabletPadControlSource: Equatable, Sendable {
    case finger
    case unknown
}

/// A tablet tool or pad event as its device reports it. A tool's position
/// is a fraction of the tablet's extent until the seat maps it.
package enum TabletInputSample: Equatable, Sendable {
    case proximity(
        deviceID: TabletDeviceID,
        tool: TabletToolDescriptor,
        timestampNs: UInt64,
        entered: Bool,
        axes: TabletAxes)
    case axes(
        deviceID: TabletDeviceID,
        toolID: TabletToolID,
        timestampNs: UInt64,
        axes: TabletAxes)
    case tip(
        deviceID: TabletDeviceID,
        toolID: TabletToolID,
        timestampNs: UInt64,
        down: Bool,
        axes: TabletAxes)
    case toolButton(
        deviceID: TabletDeviceID,
        toolID: TabletToolID,
        timestampNs: UInt64,
        button: UInt32,
        down: Bool,
        axes: TabletAxes)
    case padButton(
        deviceID: TabletDeviceID,
        timestampNs: UInt64,
        button: UInt32,
        down: Bool,
        group: UInt32,
        mode: UInt32)
    case padRing(
        deviceID: TabletDeviceID,
        timestampNs: UInt64,
        ring: UInt32,
        positionDegrees: Double?,
        source: TabletPadControlSource,
        group: UInt32,
        mode: UInt32)
    case padStrip(
        deviceID: TabletDeviceID,
        timestampNs: UInt64,
        strip: UInt32,
        position: Double?,
        source: TabletPadControlSource,
        group: UInt32,
        mode: UInt32)
    case padDial(
        deviceID: TabletDeviceID,
        timestampNs: UInt64,
        dial: UInt32,
        deltaV120: Int32,
        group: UInt32,
        mode: UInt32)

    var timestampNs: UInt64 {
        switch self {
        case .proximity(_, _, let timestampNs, _, _), .axes(_, _, let timestampNs, _),
            .tip(_, _, let timestampNs, _, _), .toolButton(_, _, let timestampNs, _, _, _),
            .padButton(_, let timestampNs, _, _, _, _), .padRing(_, let timestampNs, _, _, _, _, _),
            .padStrip(_, let timestampNs, _, _, _, _, _), .padDial(_, let timestampNs, _, _, _, _):
            return timestampNs
        }
    }
}

package enum NormalizedTabletEvent: Equatable {
    case proximityIn(
        deviceID: TabletDeviceID,
        tool: TabletToolDescriptor,
        timestampNs: UInt64,
        axes: TabletAxes)
    case axes(
        deviceID: TabletDeviceID,
        toolID: TabletToolID,
        timestampNs: UInt64,
        axes: TabletAxes)
    case tip(
        deviceID: TabletDeviceID,
        toolID: TabletToolID,
        timestampNs: UInt64,
        down: Bool,
        axes: TabletAxes)
    case toolButton(
        deviceID: TabletDeviceID,
        toolID: TabletToolID,
        timestampNs: UInt64,
        button: UInt32,
        down: Bool,
        axes: TabletAxes)
    case proximityOut(
        deviceID: TabletDeviceID,
        toolID: TabletToolID,
        timestampNs: UInt64)
    case padButton(
        deviceID: TabletDeviceID,
        timestampNs: UInt64,
        button: UInt32,
        down: Bool,
        group: UInt32,
        mode: UInt32)
    case padRing(
        deviceID: TabletDeviceID,
        timestampNs: UInt64,
        ring: UInt32,
        positionDegrees: Double?,
        source: TabletPadControlSource,
        group: UInt32,
        mode: UInt32)
    case padStrip(
        deviceID: TabletDeviceID,
        timestampNs: UInt64,
        strip: UInt32,
        position: Double?,
        source: TabletPadControlSource,
        group: UInt32,
        mode: UInt32)
    case padDial(
        deviceID: TabletDeviceID,
        timestampNs: UInt64,
        dial: UInt32,
        deltaV120: Int32,
        group: UInt32,
        mode: UInt32)
}

package struct TabletCoordinateSpace {
    package init(x: Double, y: Double, width: UInt32, height: UInt32) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    let x: Double
    let y: Double
    let width: UInt32
    let height: UInt32

    /// The event with its tool's position, a fraction of the tablet's
    /// extent, placed in `space`; without a position when there is no space.
    static func place(
        _ event: NormalizedTabletEvent, in space: TabletCoordinateSpace?
    ) -> NormalizedTabletEvent {
        func placed(_ axes: TabletAxes) -> TabletAxes {
            var axes = axes
            axes.x = space.flatMap { space in axes.x.map { space.x + $0 * Double(space.width) } }
            axes.y = space.flatMap { space in axes.y.map { space.y + $0 * Double(space.height) } }
            return axes
        }
        switch event {
        case .proximityIn(let deviceID, let tool, let timestampNs, let axes):
            return .proximityIn(
                deviceID: deviceID, tool: tool, timestampNs: timestampNs, axes: placed(axes))
        case .axes(let deviceID, let toolID, let timestampNs, let axes):
            return .axes(
                deviceID: deviceID, toolID: toolID, timestampNs: timestampNs, axes: placed(axes))
        case .tip(let deviceID, let toolID, let timestampNs, let down, let axes):
            return .tip(
                deviceID: deviceID, toolID: toolID, timestampNs: timestampNs, down: down,
                axes: placed(axes))
        case .toolButton(let deviceID, let toolID, let timestampNs, let button, let down, let axes):
            return .toolButton(
                deviceID: deviceID, toolID: toolID, timestampNs: timestampNs, button: button,
                down: down, axes: placed(axes))
        case .proximityOut, .padButton, .padRing, .padStrip, .padDial:
            return event
        }
    }
}

struct TabletSequenceNormalizer {
    private struct ActiveTool {
        let deviceID: TabletDeviceID
        let descriptor: TabletToolDescriptor
        var tipDown: Bool
        var lastTimestampNs: UInt64
    }

    private var activeTools: [TabletToolID: ActiveTool] = [:]

    mutating func normalize(_ sample: TabletInputSample) -> [NormalizedTabletEvent] {
        switch sample {
        case .proximity(let deviceID, let tool, let timestampNs, let entered, let axes):
            guard axes.isFinite else { return cancel(tool.id, at: timestampNs) }
            if entered {
                var events = cancel(tool.id, at: timestampNs)
                activeTools[tool.id] = ActiveTool(
                    deviceID: deviceID,
                    descriptor: tool,
                    tipDown: false,
                    lastTimestampNs: timestampNs)
                events.append(
                    .proximityIn(
                        deviceID: deviceID,
                        tool: tool,
                        timestampNs: timestampNs,
                        axes: axes))
                return events
            }
            guard let active = activeTools[tool.id], active.deviceID == deviceID,
                timestampNs >= active.lastTimestampNs
            else { return cancel(tool.id, at: timestampNs) }
            return cancel(tool.id, at: timestampNs)

        case .axes(let deviceID, let toolID, let timestampNs, let axes):
            guard axes.isFinite,
                update(toolID, deviceID: deviceID, timestampNs: timestampNs) != nil
            else { return cancel(toolID, at: timestampNs) }
            return [
                .axes(
                    deviceID: deviceID, toolID: toolID,
                    timestampNs: timestampNs, axes: axes)
            ]

        case .tip(let deviceID, let toolID, let timestampNs, let down, let axes):
            guard axes.isFinite,
                var active = update(toolID, deviceID: deviceID, timestampNs: timestampNs),
                active.tipDown != down
            else { return cancel(toolID, at: timestampNs) }
            active.tipDown = down
            activeTools[toolID] = active
            return [
                .tip(
                    deviceID: deviceID, toolID: toolID,
                    timestampNs: timestampNs, down: down, axes: axes)
            ]

        case .toolButton(
            let deviceID, let toolID, let timestampNs, let button, let down, let axes):
            guard axes.isFinite,
                update(toolID, deviceID: deviceID, timestampNs: timestampNs) != nil
            else { return cancel(toolID, at: timestampNs) }
            return [
                .toolButton(
                    deviceID: deviceID, toolID: toolID,
                    timestampNs: timestampNs, button: button, down: down, axes: axes)
            ]

        case .padButton(
            let deviceID, let timestampNs, let button, let down, let group, let mode):
            return [
                .padButton(
                    deviceID: deviceID, timestampNs: timestampNs,
                    button: button, down: down, group: group, mode: mode)
            ]
        case .padRing(
            let deviceID, let timestampNs, let ring, let positionDegrees, let source,
            let group, let mode):
            guard positionDegrees?.isFinite != false else { return [] }
            return [
                .padRing(
                    deviceID: deviceID, timestampNs: timestampNs, ring: ring,
                    positionDegrees: positionDegrees, source: source, group: group, mode: mode)
            ]
        case .padStrip(
            let deviceID, let timestampNs, let strip, let position, let source,
            let group, let mode):
            guard position?.isFinite != false else { return [] }
            return [
                .padStrip(
                    deviceID: deviceID, timestampNs: timestampNs, strip: strip,
                    position: position, source: source, group: group, mode: mode)
            ]
        case .padDial(
            let deviceID, let timestampNs, let dial, let deltaV120, let group, let mode):
            return [
                .padDial(
                    deviceID: deviceID, timestampNs: timestampNs, dial: dial,
                    deltaV120: deltaV120, group: group, mode: mode)
            ]
        }
    }

    mutating func deviceRemoved(_ deviceID: TabletDeviceID) -> [NormalizedTabletEvent] {
        activeTools.values
            .filter { $0.deviceID == deviceID }
            .map(\.descriptor.id)
            .sorted()
            .flatMap { cancel($0, at: nil) }
    }

    mutating func cancelAll() -> [NormalizedTabletEvent] {
        activeTools.keys.sorted().flatMap { cancel($0, at: nil) }
    }

    private mutating func update(
        _ toolID: TabletToolID,
        deviceID: TabletDeviceID,
        timestampNs: UInt64
    ) -> ActiveTool? {
        guard var active = activeTools[toolID], active.deviceID == deviceID,
            timestampNs >= active.lastTimestampNs
        else { return nil }
        active.lastTimestampNs = timestampNs
        activeTools[toolID] = active
        return active
    }

    private mutating func cancel(
        _ toolID: TabletToolID,
        at timestampNs: UInt64?
    ) -> [NormalizedTabletEvent] {
        guard let active = activeTools.removeValue(forKey: toolID) else { return [] }
        let time = max(timestampNs ?? active.lastTimestampNs, active.lastTimestampNs)
        var events: [NormalizedTabletEvent] = []
        if active.tipDown {
            events.append(
                .tip(
                    deviceID: active.deviceID, toolID: toolID,
                    timestampNs: time, down: false, axes: TabletAxes()))
        }
        events.append(
            .proximityOut(
                deviceID: active.deviceID, toolID: toolID, timestampNs: time))
        return events
    }
}

enum InputTabletNormalize {
    /// Describe a tablet the source numbers `id`, in the group it numbers
    /// `groupID`.
    @unsafe static func deviceDescriptor(
        _ device: OpaquePointer, id: TabletDeviceID, groupID: UInt64
    ) -> TabletDeviceDescriptor {
        let sysname = unsafe String(cString: libinput_device_get_sysname(device))
        return TabletDeviceDescriptor(
            id: id,
            groupID: groupID,
            name: unsafe String(cString: libinput_device_get_name(device)),
            vendorID: unsafe libinput_device_get_id_vendor(device),
            productID: unsafe libinput_device_get_id_product(device),
            path: "/dev/input/\(sysname)")
    }

    @unsafe static func padDescriptor(
        _ device: OpaquePointer, descriptor: TabletDeviceDescriptor
    ) -> TabletPadDescriptor {
        let buttonCount = UInt32(max(0, unsafe libinput_device_tablet_pad_get_num_buttons(device)))
        let ringCount = UInt32(max(0, unsafe libinput_device_tablet_pad_get_num_rings(device)))
        let stripCount = UInt32(max(0, unsafe libinput_device_tablet_pad_get_num_strips(device)))
        let dialCount: UInt32 = 0
        let groupCount = max(0, unsafe libinput_device_tablet_pad_get_num_mode_groups(device))
        var groups: [TabletPadGroupDescriptor] = []
        for index in 0..<groupCount {
            guard
                let group = unsafe libinput_device_tablet_pad_get_mode_group(
                    device, UInt32(index))
            else { continue }
            groups.append(
                TabletPadGroupDescriptor(
                    index: UInt32(index),
                    modeCount: unsafe libinput_tablet_pad_mode_group_get_num_modes(group),
                    buttons: (0..<buttonCount).filter {
                        unsafe libinput_tablet_pad_mode_group_has_button(group, $0) != 0
                    },
                    rings: (0..<ringCount).filter {
                        unsafe libinput_tablet_pad_mode_group_has_ring(group, $0) != 0
                    },
                    strips: (0..<stripCount).filter {
                        unsafe libinput_tablet_pad_mode_group_has_strip(group, $0) != 0
                    },
                    dials: []))
        }
        return TabletPadDescriptor(
            device: descriptor, buttonCount: buttonCount, ringCount: ringCount,
            stripCount: stripCount, dialCount: dialCount, groups: groups)
    }

    /// Read a tablet event of `deviceID`, the source's number for its
    /// device, naming its tool by the number `toolID` gives it; nil for
    /// another kind of event. A tool's position is a fraction of the
    /// tablet's extent.
    @unsafe static func translate(
        _ event: OpaquePointer,
        deviceID: TabletDeviceID,
        toolID: (OpaquePointer) -> TabletToolID
    ) -> TabletInputSample? {
        let type = unsafe libinput_event_get_type(event)

        switch type {
        case LIBINPUT_EVENT_TABLET_TOOL_AXIS,
            LIBINPUT_EVENT_TABLET_TOOL_PROXIMITY,
            LIBINPUT_EVENT_TABLET_TOOL_TIP,
            LIBINPUT_EVENT_TABLET_TOOL_BUTTON:
            guard let toolEvent = unsafe libinput_event_get_tablet_tool_event(event),
                let tool = unsafe libinput_event_tablet_tool_get_tool(toolEvent)
            else { return nil }
            let toolID = unsafe toolID(tool)
            let time = unsafe libinput_event_tablet_tool_get_time_usec(toolEvent) &* 1_000
            let axes = unsafe axes(toolEvent)
            switch type {
            case LIBINPUT_EVENT_TABLET_TOOL_PROXIMITY:
                return unsafe .proximity(
                    deviceID: deviceID,
                    tool: toolDescriptor(tool, id: toolID),
                    timestampNs: time,
                    entered: libinput_event_tablet_tool_get_proximity_state(toolEvent)
                        == LIBINPUT_TABLET_TOOL_PROXIMITY_STATE_IN,
                    axes: axes)
            case LIBINPUT_EVENT_TABLET_TOOL_AXIS:
                return .axes(
                    deviceID: deviceID, toolID: toolID,
                    timestampNs: time, axes: axes)
            case LIBINPUT_EVENT_TABLET_TOOL_TIP:
                return unsafe .tip(
                    deviceID: deviceID, toolID: toolID, timestampNs: time,
                    down: libinput_event_tablet_tool_get_tip_state(toolEvent)
                        == LIBINPUT_TABLET_TOOL_TIP_DOWN,
                    axes: axes)
            default:
                return unsafe .toolButton(
                    deviceID: deviceID, toolID: toolID, timestampNs: time,
                    button: libinput_event_tablet_tool_get_button(toolEvent),
                    down: libinput_event_tablet_tool_get_button_state(toolEvent)
                        == LIBINPUT_BUTTON_STATE_PRESSED,
                    axes: axes)
            }

        case LIBINPUT_EVENT_TABLET_PAD_BUTTON,
            LIBINPUT_EVENT_TABLET_PAD_RING,
            LIBINPUT_EVENT_TABLET_PAD_STRIP:
            guard let pad = unsafe libinput_event_get_tablet_pad_event(event) else { return nil }
            let time = unsafe libinput_event_tablet_pad_get_time_usec(pad) &* 1_000
            let mode = unsafe libinput_event_tablet_pad_get_mode(pad)
            let group = unsafe libinput_event_tablet_pad_get_mode_group(pad)
            let groupIndex = unsafe modeGroupIndex(group) ?? 0
            switch type {
            case LIBINPUT_EVENT_TABLET_PAD_BUTTON:
                return unsafe .padButton(
                    deviceID: deviceID, timestampNs: time,
                    button: libinput_event_tablet_pad_get_button_number(pad),
                    down: libinput_event_tablet_pad_get_button_state(pad)
                        == LIBINPUT_BUTTON_STATE_PRESSED,
                    group: groupIndex, mode: mode)
            case LIBINPUT_EVENT_TABLET_PAD_RING:
                let position = unsafe libinput_event_tablet_pad_get_ring_position(pad)
                return unsafe .padRing(
                    deviceID: deviceID, timestampNs: time,
                    ring: libinput_event_tablet_pad_get_ring_number(pad),
                    positionDegrees: position < 0 ? nil : position,
                    source: padSource(libinput_event_tablet_pad_get_ring_source(pad)),
                    group: groupIndex, mode: mode)
            case LIBINPUT_EVENT_TABLET_PAD_STRIP:
                let position = unsafe libinput_event_tablet_pad_get_strip_position(pad)
                return unsafe .padStrip(
                    deviceID: deviceID, timestampNs: time,
                    strip: libinput_event_tablet_pad_get_strip_number(pad),
                    position: position < 0 ? nil : position,
                    source: padSource(libinput_event_tablet_pad_get_strip_source(pad)),
                    group: groupIndex, mode: mode)
            default:
                return nil
            }
        default:
            return nil
        }
    }

    @unsafe private static func toolDescriptor(
        _ tool: OpaquePointer,
        id: TabletToolID
    ) -> TabletToolDescriptor {
        var capabilities: TabletToolCapabilities = []
        if unsafe libinput_tablet_tool_has_pressure(tool) != 0 { capabilities.insert(.pressure) }
        if unsafe libinput_tablet_tool_has_distance(tool) != 0 { capabilities.insert(.distance) }
        if unsafe libinput_tablet_tool_has_tilt(tool) != 0 { capabilities.insert(.tilt) }
        if unsafe libinput_tablet_tool_has_rotation(tool) != 0 { capabilities.insert(.rotation) }
        if unsafe libinput_tablet_tool_has_slider(tool) != 0 { capabilities.insert(.slider) }
        if unsafe libinput_tablet_tool_has_wheel(tool) != 0 { capabilities.insert(.wheel) }
        return unsafe TabletToolDescriptor(
            id: id,
            kind: toolKind(libinput_tablet_tool_get_type(tool)),
            serial: libinput_tablet_tool_get_serial(tool),
            hardwareID: libinput_tablet_tool_get_tool_id(tool),
            capabilities: capabilities)
    }

    @unsafe private static func axes(_ event: OpaquePointer) -> TabletAxes {
        var result = TabletAxes()
        // The transform is linear in the extent it maps to, so a unit extent
        // gives the fraction any layout's extent scales.
        if unsafe libinput_event_tablet_tool_x_has_changed(event) != 0 {
            result.x = unsafe libinput_event_tablet_tool_get_x_transformed(event, 1)
        }
        if unsafe libinput_event_tablet_tool_y_has_changed(event) != 0 {
            result.y = unsafe libinput_event_tablet_tool_get_y_transformed(event, 1)
        }
        if unsafe libinput_event_tablet_tool_pressure_has_changed(event) != 0 {
            result.pressure = unsafe libinput_event_tablet_tool_get_pressure(event)
        }
        if unsafe libinput_event_tablet_tool_distance_has_changed(event) != 0 {
            result.distance = unsafe libinput_event_tablet_tool_get_distance(event)
        }
        if unsafe libinput_event_tablet_tool_tilt_x_has_changed(event) != 0 {
            result.tiltX = unsafe libinput_event_tablet_tool_get_tilt_x(event)
        }
        if unsafe libinput_event_tablet_tool_tilt_y_has_changed(event) != 0 {
            result.tiltY = unsafe libinput_event_tablet_tool_get_tilt_y(event)
        }
        if unsafe libinput_event_tablet_tool_rotation_has_changed(event) != 0 {
            result.rotationDegrees = unsafe libinput_event_tablet_tool_get_rotation(event)
        }
        if unsafe libinput_event_tablet_tool_slider_has_changed(event) != 0 {
            result.slider = unsafe libinput_event_tablet_tool_get_slider_position(event)
        }
        if unsafe libinput_event_tablet_tool_wheel_has_changed(event) != 0 {
            result.wheelDegrees = unsafe libinput_event_tablet_tool_get_wheel_delta(event)
            result.wheelClicks = unsafe Int32(
                libinput_event_tablet_tool_get_wheel_delta_discrete(event))
        }
        return result
    }

    @unsafe private static func modeGroupIndex(
        _ group: OpaquePointer?
    ) -> UInt32? {
        guard let group = unsafe group else { return nil }
        return unsafe libinput_tablet_pad_mode_group_get_index(group)
    }

    @unsafe private static func toolKind(_ kind: libinput_tablet_tool_type) -> TabletToolKind {
        switch kind {
        case LIBINPUT_TABLET_TOOL_TYPE_ERASER: return .eraser
        case LIBINPUT_TABLET_TOOL_TYPE_BRUSH: return .brush
        case LIBINPUT_TABLET_TOOL_TYPE_PENCIL: return .pencil
        case LIBINPUT_TABLET_TOOL_TYPE_AIRBRUSH: return .airbrush
        case LIBINPUT_TABLET_TOOL_TYPE_MOUSE: return .mouse
        case LIBINPUT_TABLET_TOOL_TYPE_LENS: return .lens
        default: return .pen
        }
    }

    private static func padSource(_ source: libinput_tablet_pad_ring_axis_source)
        -> TabletPadControlSource
    {
        source == LIBINPUT_TABLET_PAD_RING_SOURCE_FINGER ? .finger : .unknown
    }

    private static func padSource(_ source: libinput_tablet_pad_strip_axis_source)
        -> TabletPadControlSource
    {
        source == LIBINPUT_TABLET_PAD_STRIP_SOURCE_FINGER ? .finger : .unknown
    }
}
