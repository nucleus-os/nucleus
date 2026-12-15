/// One ticket per committed Wayland role. Object IDs can be reused after destruction.
package final class SurfaceTicket {
    let serial: UInt64
    package let objectID: UInt32

    package init(serial: UInt64, objectID: UInt32) {
        self.serial = serial
        self.objectID = objectID
    }
}

/// Both halves may arrive first. Removing either half retires the pair, and
/// a delayed removal cannot consume a replacement with the same numerical ID.
struct SurfacePairings {
    private var windows: [UInt64: XwaylandSurface] = [:]
    private var tickets: [UInt64: SurfaceTicket] = [:]

    mutating func register(_ window: XwaylandSurface, serial: UInt64) -> SurfaceTicket? {
        guard serial != 0, window.serial == nil, windows[serial] == nil else { return nil }
        window.serial = serial
        windows[serial] = window
        return tickets[serial]
    }

    mutating func register(_ ticket: SurfaceTicket) -> XwaylandSurface? {
        guard ticket.serial != 0, tickets[ticket.serial] == nil else { return nil }
        tickets[ticket.serial] = ticket
        return windows[ticket.serial]
    }

    mutating func remove(_ window: XwaylandSurface) {
        guard let serial = window.serial, windows[serial] === window else { return }
        windows[serial] = nil
        tickets[serial] = nil
        window.serial = nil
    }

    mutating func remove(_ ticket: SurfaceTicket) -> XwaylandSurface? {
        guard tickets[ticket.serial] === ticket else { return nil }
        tickets[ticket.serial] = nil
        let window = windows.removeValue(forKey: ticket.serial)
        window?.serial = nil
        return window
    }
}
