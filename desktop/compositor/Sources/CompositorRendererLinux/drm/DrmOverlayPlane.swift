import Glibc
internal import RenderModel

/// The plane an output shows part of a frame on, above its primary plane and
/// below its cursor. What it shows is opaque: hardware blends as the display
/// encodes, which is not how the compositor blends.
struct DrmOverlayPlane: Sendable, Equatable {
    /// What one commit shows on the plane: a framebuffer's own `area`, where
    /// it lies on the output. Nothing is scaled.
    struct State: Sendable, Equatable {
        var framebufferID: UInt32
        var inFenceFD: Int32 = -1
        var area: RegionRect
        /// What the plane converts the framebuffer with; nil bypasses it.
        var planeColor: DrmPlaneColorSolution?
    }

    let planeId: UInt32
    let props: PlaneAtomicProps
    /// The property that says how the plane blends, and its opaque value.
    let blendMode: DrmPropertyValue?
    let colorPipelines: DrmPlaneColorPipelines?

    struct DrmPropertyValue: Sendable, Equatable {
        let property: UInt32
        let value: UInt64
    }

    /// Nil where the plane cannot be placed and fenced, or does not lie
    /// between `primary` and `cursor`.
    static func make(
        planeId: UInt32, plane: [DrmPropertyEntry], primary: [DrmPropertyEntry],
        cursor: [DrmPropertyEntry], colorPipelines: DrmPlaneColorPipelines?
    ) -> DrmOverlayPlane? {
        let props = PlaneAtomicProps(plane)
        guard props.hasRequired, props.inFenceFd != 0 else { return nil }
        // A driver without the property has one order: overlays between the
        // primary plane and the cursor.
        func position(_ entries: [DrmPropertyEntry]) -> UInt64? {
            DrmProperties.findValue(in: entries, name: "zpos")
        }
        if let own = position(plane) {
            if let below = position(primary), below >= own { return nil }
            if let above = position(cursor), above <= own { return nil }
        }
        let blend = plane.first { $0.name == "pixel blend mode" }
        return DrmOverlayPlane(
            planeId: planeId, props: props,
            blendMode: blend.flatMap { blend in
                blend.enumValue(named: "None").map {
                    DrmPropertyValue(property: blend.id, value: $0)
                }
            }, colorPipelines: colorPipelines)
    }

    /// Show `state`, or nothing for nil. False when its color cannot be
    /// programmed.
    func add(
        _ state: State?, crtc: UInt32, blobs: () -> DrmPlaneColorBlobs,
        into builder: inout AtomicRequestBuilder
    ) -> Bool {
        func add(_ property: UInt32, _ value: UInt64, _ label: String) {
            builder.add(
                objectId: planeId, propertyId: property, value: value, label: "overlay.\(label)")
        }
        add(props.fbId, UInt64(state?.framebufferID ?? 0), "FB_ID")
        add(props.crtcId, state == nil ? 0 : UInt64(crtc), "CRTC_ID")
        if let state {
            let area = state.area
            precondition(area.x >= 0 && area.y >= 0, "an overlay shows part of its output")
            add(props.srcX, UInt64(area.x) << 16, "SRC_X")
            add(props.srcY, UInt64(area.y) << 16, "SRC_Y")
            add(props.srcW, UInt64(area.width) << 16, "SRC_W")
            add(props.srcH, UInt64(area.height) << 16, "SRC_H")
            add(props.crtcX, UInt64(area.x), "CRTC_X")
            add(props.crtcY, UInt64(area.y), "CRTC_Y")
            add(props.crtcW, UInt64(area.width), "CRTC_W")
            add(props.crtcH, UInt64(area.height), "CRTC_H")
            if let blendMode { add(blendMode.property, blendMode.value, "pixel blend mode") }
            if state.inFenceFD >= 0 {
                add(props.inFenceFd, UInt64(UInt32(bitPattern: state.inFenceFD)), "IN_FENCE_FD")
            }
        }
        guard let colorPipelines else { return state?.planeColor == nil }
        return colorPipelines.add(
            state?.planeColor, blobs: blobs(), plane: planeId, into: &builder)
    }
}
