internal import struct NucleusPresentation.OutputPixelRect

/// A rectangle of an output's pixels.
package struct FrameCopyRegion: Sendable, Equatable {
    package var x: Int32
    package var y: Int32
    package var width: Int32
    package var height: Int32

    package init(x: Int32, y: Int32, width: Int32, height: Int32) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

package struct FrameDamage: Sendable {
    package var rects: [PhysicalRect]
    package var bounds: PhysicalRect?
    package var full: Bool

    package static func plan(
        plan: FramePlan, previous: [LayerAppearance: LayerFrameSnapshot]?,
        forceFull: Bool, width: UInt32, height: UInt32, cursorDamage: [FrameCopyRegion] = []
    ) -> FrameDamage {
        let fullRect = PhysicalRect(x: 0, y: 0, width: width, height: height)
        guard !forceFull, let previous else {
            return FrameDamage(rects: [fullRect], bounds: fullRect, full: true)
        }
        let accumulator = DamageAccumulator()
        let allIDs = Set(previous.keys).union(plan.layerSnapshots.keys)
        var structural = false
        for id in allIDs {
            let old = previous[id]
            let new = plan.layerSnapshots[id]
            // A structural change damages the frame that makes it: the
            // previous frame's already drew its own.
            structural = structural || new?.structural == true
            // A Wayland surface deliberately retains one stable texture handle
            // across buffer generations. Its geometry/signature can therefore be
            // unchanged while the sampled pixels are new; the render-model content
            // damage bit is the authoritative invalidation for that commit.
            if old != new || new?.contentDamaged == true {
                let canUseLocalizedContentDamage =
                    old?.rect == new?.rect
                    && old?.compositeSignature == new?.compositeSignature
                    && old?.structural == false
                    && new?.structural == false
                    && new?.contentDamaged == true
                if canUseLocalizedContentDamage,
                    let localized = new?.localizedContentDamage
                {
                    accumulator.addRect(localized)
                } else {
                    if let old { accumulator.addRect(old.rect) }
                    if let new { accumulator.addRect(new.rect) }
                }
            }
        }
        if structural {
            for snapshot in previous.values { accumulator.addRect(snapshot.rect) }
            for snapshot in plan.layerSnapshots.values { accumulator.addRect(snapshot.rect) }
        }
        let blurRegions: [PhysicalRect] = plan.resourceSummary.backdrops.map {
            let rect = $0.sampleRegion
            return PhysicalRect(
                x: Int32(rect.x.rounded(.down)), y: Int32(rect.y.rounded(.down)),
                width: UInt32(max(0, (rect.x + rect.w).rounded(.up) - rect.x.rounded(.down))),
                height: UInt32(max(0, (rect.y + rect.h).rounded(.up) - rect.y.rounded(.down))))
        }
        reconcileBackdropBlurDamage(accumulator, blurRegions)
        // A cursor is above the backdrops. Its motion cannot change a
        // blur input, even where the image overlaps the blur region.
        for rect in cursorDamage {
            accumulator.addRect(
                PhysicalRect(
                    x: rect.x, y: rect.y,
                    width: UInt32(clamping: rect.width), height: UInt32(clamping: rect.height)))
        }
        let rects = accumulator.rects.compactMap { clampDamageRectToTarget($0, width, height) }
        let bounds = DamageAccumulatorBounds.bounds(rects)
        let full = bounds.map { damageBoundsCoverTarget($0, width, height) } ?? false
        return FrameDamage(
            rects: full ? [fullRect] : rects, bounds: full ? fullRect : bounds, full: full)
    }
}

private enum DamageAccumulatorBounds {
    static func bounds(_ rects: [PhysicalRect]) -> PhysicalRect? {
        guard let first = rects.first else { return nil }
        var left = Int64(first.x)
        var top = Int64(first.y)
        var right = left + Int64(first.width)
        var bottom = top + Int64(first.height)
        for rect in rects.dropFirst() {
            left = min(left, Int64(rect.x))
            top = min(top, Int64(rect.y))
            right = max(right, Int64(rect.x) + Int64(rect.width))
            bottom = max(bottom, Int64(rect.y) + Int64(rect.height))
        }
        return PhysicalRect(
            x: Int32(left), y: Int32(top),
            width: UInt32(right - left), height: UInt32(bottom - top))
    }
}
