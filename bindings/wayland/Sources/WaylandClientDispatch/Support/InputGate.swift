#if os(Linux)
/// A pointer, touch or hold event as the connection's thread reads it.
package enum WaylandInputEvent: Sendable, Equatable {
    case pointerEntered, pointerLeft
    /// Motion, a button or a warp.
    case pointerChanged
    case axisSource(UInt32)
    case axis(time: UInt32, vertical: Bool, value: Double)
    case axisStop(time: UInt32)
    /// A wheel's detents and other detail of an axis event.
    case axisDetail
    case pointerFrame
    case touchDown(id: Int32, x: Double, y: Double)
    case touchMotion(time: UInt32, id: Int32, x: Double, y: Double)
    case touchUp(time: UInt32, id: Int32)
    case touchCancel
    /// Fingers rest on the trackpad.
    case hold(time: UInt32)
}

/// Decides on the connection's thread whether input goes to the UI.
///
/// The events of one `wl_pointer.frame` are one message, so they go one way
/// together. Messages it admits reach the UI in order, each announced there by
/// the serial it was given.
package protocol WaylandInputGate: AnyObject, Sendable {
    /// The serial of a message for the UI, or nil for one the UI never sees.
    func admit(_ events: [WaylandInputEvent]) -> UInt64?
    /// Which events of an admitted message the UI still handles.
    func deliver(_ serial: UInt64) -> WaylandInputDelivery
}

package enum WaylandInputDelivery: Sendable, Equatable {
    case all
    /// Everything but the distance scrolled.
    case withoutAxes
    case none

    func includes(_ event: WaylandInputEvent) -> Bool {
        switch (self, event) {
        case (.none, _), (.withoutAxes, .axis): false
        default: true
        }
    }
}

extension NativeClient {
    /// Post an input event past the gate of the proxy it came from.
    func postInput(
        _ event: WaylandInputEvent, to target: ClientRoute, _ delivery: @escaping Delivery
    ) {
        guard let gate = target.gate.withLock({ $0 }) else {
            post(bytes: 0, rights: 0, delivery)
            return
        }
        // Pointers have frames since version 5.
        switch event {
        case .touchDown, .touchMotion, .touchUp, .touchCancel, .hold:
            admit([(event, delivery)], through: gate)
        case .pointerFrame:
            pointerFrame.append((event, delivery))
            let frame = pointerFrame
            pointerFrame.removeAll(keepingCapacity: true)
            admit(frame, through: gate)
        default:
            if target.version < 5 {
                admit([(event, delivery)], through: gate)
            } else {
                pointerFrame.append((event, delivery))
            }
        }
    }

    private func admit(
        _ message: [(event: WaylandInputEvent, delivery: Delivery)],
        through gate: any WaylandInputGate
    ) {
        guard let serial = gate.admit(message.map(\.event)) else { return }
        post(bytes: 0, rights: 0) { session in
            let verdict = gate.deliver(serial)
            for (event, delivery) in message where verdict.includes(event) { delivery(session) }
        }
    }
}

extension WaylandProxy {
    /// Send this proxy's input through `gate`.
    package func installGate(_ gate: any WaylandInputGate) {
        route.gate.withLock { $0 = gate }
    }
}
#endif
