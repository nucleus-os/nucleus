package import RenderModel

/// A frame that one client's opaque surface fills, pixel for pixel, with what
/// lies above it. A display can show the client's buffer by itself and the
/// finished picture of `area` over it.
package struct ClientCover: Sendable, Equatable {
    package let clientSurfaceID: UInt64
    /// The box around everything drawn above the client; nil where nothing is.
    package let area: RegionRect?
    /// What drawing `area` draws: also what its backdrops sample around it.
    package let composed: Region

    package init(clientSurfaceID: UInt64, area: RegionRect?, composed: Region) {
        self.clientSurfaceID = clientSurfaceID
        self.area = area
        self.composed = composed
    }
}

extension FramePlan {
    /// The client under everything the frame draws; nil where the frame's
    /// lowest operation is not one client's surface over the whole output.
    /// Operations hidden below it are already gone from the plan.
    package var clientCover: ClientCover? {
        let output = RegionRect(
            x: 0, y: 0, width: Int32(clamping: frame.width), height: Int32(clamping: frame.height))
        guard output.width > 0, output.height > 0, case .textureQuad(let quad)? = ops.first,
            quad.role == .content, let texture = quad.texture, texture.isValid,
            quad.foregroundVibrancy == nil, quad.maskRRect == nil, quad.opaqueRect == quad.dst,
            quad.dst.x == 0, quad.dst.y == 0, quad.dst.w >= Float(output.width),
            quad.dst.h >= Float(output.height),
            quad.src == quad.dst, quad.transform == .none
        else { return nil }
        let above = ops.dropFirst()
        let area = above.reduce(nil as RegionRect?) { area, op in
            guard let drawn = op.footprint?.intersection(output) else { return area }
            return area?.union(drawn) ?? drawn
        }
        var composed = area.map { Region($0) } ?? Region()
        // A backdrop drawn at all needs everything it samples drawn first,
        // which can reach another.
        var samples = resourceSummary.backdrops.compactMap {
            $0.sampleRegion.outwardRect?.intersection(output)
        }
        while let next = samples.firstIndex(where: {
            !Region($0).intersection(composed).isEmpty
        }) {
            composed.formUnion(Region(samples.remove(at: next)))
        }
        return ClientCover(clientSurfaceID: texture.raw, area: area, composed: composed)
    }
}
