/// Renderer-independent startup acceptance facts for one desktop surface.

#if os(Linux)
package struct BitmeadowWindowClientStartupSurface: Sendable, Equatable {
    package var outputID: UInt32
    package var surfaceID: UInt64
    package var renderOutputID: UInt64?
    package var contentReady: Bool

    package init(
        outputID: UInt32,
        surfaceID: UInt64,
        renderOutputID: UInt64?,
        contentReady: Bool
    ) {
        self.outputID = outputID
        self.surfaceID = surfaceID
        self.renderOutputID = renderOutputID
        self.contentReady = contentReady
    }
}

/// Monotonic startup acceptance state. A surface counts only when a frame was
/// accepted after its required content became ready; configuration alone and a
/// placeholder frame cannot satisfy the session protocol.
package struct BitmeadowWindowClientStartupReadinessTracker: Sendable, Equatable {
    private var acceptedSurfaceIDs = Set<UInt64>()

    package init() {}

    /// Whether every live output shows a surface of each kind in `required`,
    /// such as its wallpaper and its bar, counting the frames just posted.
    package mutating func observe(
        postedRenderOutputIDs: Set<UInt64>,
        liveOutputIDs: Set<UInt32>,
        required: [[BitmeadowWindowClientStartupSurface]]
    ) -> Bool {
        for surface in required.joined()
        where surface.contentReady
            && surface.renderOutputID.map(
                postedRenderOutputIDs.contains) == true
        {
            acceptedSurfaceIDs.insert(surface.surfaceID)
        }

        guard !liveOutputIDs.isEmpty else { return false }
        return liveOutputIDs.allSatisfy { outputID in
            required.allSatisfy { surfaces in
                surfaces.first { $0.outputID == outputID }
                    .map { acceptedSurfaceIDs.contains($0.surfaceID) } == true
            }
        }
    }
}
#endif
