/// Hashes lowered operations, to tell whether an appearance draws what it
/// drew before. The value never leaves the process or outlives its target's
/// history.
struct DrawingHasher {
    private(set) var state: UInt64 = 0x9ea3_7281_71fd_4c5b

    private mutating func combine(_ value: UInt64) {
        state = (state ^ value) &* 0x9e37_79b9_7f4a_7c15
        state ^= state >> 32
    }

    private mutating func combine(_ values: Float...) {
        for value in values { combine(UInt64(value.bitPattern)) }
    }

    private mutating func combine(_ value: Float4) { combine(value.0, value.1, value.2, value.3) }

    private mutating func combine(_ rect: PlanRect) { combine(rect.x, rect.y, rect.w, rect.h) }

    private mutating func combine(_ rect: PlanRect?) {
        combine(UInt64(rect == nil ? 0 : 1))
        if let rect { combine(rect) }
    }

    private mutating func combine(_ mask: RRectMask?) {
        combine(UInt64(mask == nil ? 0 : 1))
        if let mask {
            combine(mask.rect)
            combine(mask.radii)
        }
    }

    /// Composition stays fixed across a paint replacement. Fold the
    /// ordered paint identities in separately so a retained appearance
    /// with one paint can reproduce the same key without walking commands.
    private var paints: UInt64 = 0
    var drawing: UInt64 { state ^ paints }

    static func paintKey(_ raw: UInt64) -> UInt64 { raw &* 0x9e37_79b9_7f4a_7c15 }

    mutating func combine(_ op: PlanOp, samplesBehindWindow: Bool = false) {
        switch op {
        case .textureQuad(let quad):
            combine(UInt64(1))
            combine(UInt64(bitPattern: Int64(quad.role.hashValue)))
            if quad.role == .paint {
                paints = Self.paintKey(paints ^ (quad.texture?.raw ?? 0))
            } else {
                combine(quad.texture?.raw ?? 0)
            }
            combine(quad.dst)
            combine(quad.unclippedPaintDestination ?? quad.dst)
            combine(quad.paintWidth)
            combine(quad.src)
            combine(UInt64(quad.transform.rawValue))
            combine(quad.alpha)
            combine(UInt64(quad.blendMode == .src ? 1 : 0))
            combine(quad.maskRRect)
            if let vibrancy = quad.foregroundVibrancy {
                combine(vibrancy.backdropGroupId)
                combine(UInt64(vibrancy.variant.rawValue))
            }
        case .fillQuad(let quad):
            combine(UInt64(2))
            combine(quad.dst)
            combine(quad.color)
            combine(UInt64(quad.blendMode == .src ? 1 : 0))
            combine(quad.maskRRect)
        case .visualStyle(let quad):
            combine(UInt64(3))
            combine(quad.dst)
            for value in [
                quad.backgroundColor, quad.borderWidths, quad.borderTopColor,
                quad.borderRightColor, quad.borderBottomColor, quad.borderLeftColor,
                quad.cornerRadii,
            ] { combine(value) }
            combine(quad.alpha)
        case .shadowQuad(let quad):
            combine(UInt64(4))
            combine(quad.shape)
            combine(quad.cornerRadii)
            combine(quad.blurSigma, quad.scale.x, quad.scale.y)
            combine(quad.color)
            combine(quad.alpha)
        case .backdrop(let spec):
            combine(UInt64(5))
            combine(UInt64(spec.enabled ? 1 : 0))
            combine(spec.clearBlurSigma ?? -1)
            combine(UInt64(samplesBehindWindow ? 1 : 0))
            combine(spec.region)
            switch spec.shape {
            case .rect(let rect):
                combine(UInt64(0))
                combine(rect)
            case .rrect(let rect, let radii):
                combine(UInt64(1))
                combine(rect)
                combine(radii)
            }
            switch spec.mask {
            case .none: combine(UInt64(0))
            case .roundedRect(let radius):
                combine(UInt64(1))
                combine(radius)
            case .image(let handle):
                combine(UInt64(2))
                combine(handle.raw)
            }
            combine(spec.tintRgba)
            combine(UInt64(spec.blur.levels))
            combine(
                spec.tintBlend, spec.alpha, spec.blur.offset, spec.saturation, spec.noise)
            combine(spec.solidFallbackRgba)
            combine(UInt64(spec.foregroundVariant.rawValue))
        }
    }
}
