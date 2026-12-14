// What a performance lease raises: a floor under a GPU's graphics and
// memory clocks, chosen per GPU generation by measurement, and the system
// the service reaches to find GPUs, authorize holders, and set floors.

/// A floor under a GPU's clocks.
package struct ClockFloor: Sendable, Equatable {
    package var graphicsMHz: UInt32
    package var memoryMHz: UInt32

    package init(graphicsMHz: UInt32, memoryMHz: UInt32) {
        self.graphicsMHz = graphicsMHz
        self.memoryMHz = memoryMHz
    }

    /// The floor under which a GPU generation, named by its CUDA compute
    /// capability, composes a 4K frame within a 120 Hz refresh from the
    /// first frame after idle. A generation nobody measured gets none.
    ///
    /// - 8.9, the RTX 40 series: a graphics floor alone leaves the memory at
    ///   810 MHz and composites over budget, so the floor holds both, at the
    ///   lowest memory clock above that (the GPU clock responsiveness plan,
    ///   Phase 1).
    package static func measured(computeCapability major: Int, _ minor: Int) -> ClockFloor? {
        switch (major, minor) {
        case (8, 9): ClockFloor(graphicsMHz: 900, memoryMHz: 5001)
        default: nil
        }
    }
}

/// A GPU a lease names, and the floor it takes.
package struct LeaseDevice: Sendable, Equatable {
    /// The DRM render node a client names it by, such as `renderD128`.
    package var renderNode: String
    /// Its PCI bus ID as NVML names it, such as `00000000:03:00.0`.
    package var busID: String
    /// The seat udev assigned it.
    package var seat: String
    package var floor: ClockFloor

    package init(renderNode: String, busID: String, seat: String, floor: ClockFloor) {
        self.renderNode = renderNode
        self.busID = busID
        self.seat = seat
        self.floor = floor
    }
}

/// What the lease server reaches outside itself.
package protocol LeaseSystem {
    /// The GPU the render node `renderNode` belongs to, when it can take a
    /// floor: a GPU of a driver and generation the service knows.
    func device(renderNode: String) -> LeaseDevice?
    /// Whether the user `uid` has a login session active on `seat`.
    func userIsActive(uid: UInt32, onSeat seat: String) -> Bool
    /// Raise `device`'s clocks to its floor; whether that took.
    func setFloor(on device: LeaseDevice) -> Bool
    /// Let `device`'s clocks fall to the driver's own choice.
    func clearFloor(busID: String)
    /// Record a change worth the system log.
    func log(_ message: String)
}
