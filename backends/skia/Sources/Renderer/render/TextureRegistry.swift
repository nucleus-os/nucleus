// `TextureRegistry` maps an ownership-namespaced opaque texture handle to a
// sampleable Skia `Image`, with a content revision (so a producer can skip
// re-upload of unchanged content) and a refcount (governing eviction). Small
// paint/decoration nodes pack into a
// guillotine atlas; live client SHM content uses Graphite-owned mutable backend
// textures staged by FrameDriver; imported client images wrap borrowed backend
// textures.
//
// The allocator, atlas, and registry bookkeeping are pure and tested
// hardware-independently (raster images need no GPU). Wrapping GPU-API images
// belongs to the rendering backend; the registry only holds the result.

import SkiaGraphiteBridge

/// Reclaimable 2D rect allocator with free-list coalescing: best-fit on the
/// short axis, split along the axis that leaves the larger leftover strip
/// intact, coalesce adjacent free rects on free.
struct GuillotineAllocator {
    struct Rect: Equatable {
        var x: UInt32
        var y: UInt32
        var w: UInt32
        var h: UInt32
    }

    let pageWidth: UInt32
    let pageHeight: UInt32
    private var freeRects: [Rect]
    private(set) var usedArea: UInt64

    init(width: UInt32, height: UInt32) {
        pageWidth = width
        pageHeight = height
        freeRects = [Rect(x: 0, y: 0, w: width, h: height)]
        usedArea = 0
    }

    mutating func allocate(w: UInt32, h: UInt32) -> (x: UInt32, y: UInt32)? {
        if w == 0 || h == 0 { return nil }
        var bestIdx: Int? = nil
        var bestScore: UInt64 = .max
        for (i, r) in freeRects.enumerated() {
            if w > r.w || h > r.h { continue }
            let score = UInt64(min(r.w - w, r.h - h))
            if score < bestScore {
                bestScore = score
                bestIdx = i
                if score == 0 { break }
            }
        }
        guard let idx = bestIdx else { return nil }
        let chosen = freeRects[idx]
        freeRects.swapAt(idx, freeRects.count - 1)
        freeRects.removeLast()

        let leftoverW = chosen.w - w
        let leftoverH = chosen.h - h
        if leftoverW > leftoverH {
            if leftoverW > 0 {
                freeRects.append(Rect(x: chosen.x + w, y: chosen.y, w: leftoverW, h: chosen.h))
            }
            if leftoverH > 0 {
                freeRects.append(Rect(x: chosen.x, y: chosen.y + h, w: w, h: leftoverH))
            }
        } else {
            if leftoverH > 0 {
                freeRects.append(Rect(x: chosen.x, y: chosen.y + h, w: chosen.w, h: leftoverH))
            }
            if leftoverW > 0 {
                freeRects.append(Rect(x: chosen.x + w, y: chosen.y, w: leftoverW, h: h))
            }
        }
        usedArea += UInt64(w) * UInt64(h)
        return (chosen.x, chosen.y)
    }

    mutating func free(x: UInt32, y: UInt32, w: UInt32, h: UInt32) {
        if w == 0 || h == 0 { return }
        freeRects.append(Rect(x: x, y: y, w: w, h: h))
        let area = UInt64(w) * UInt64(h)
        usedArea = usedArea >= area ? usedArea - area : 0
        coalesce()
    }

    private mutating func coalesce() {
        var changed = true
        while changed {
            changed = false
            var i = 0
            outer: while i < freeRects.count {
                var j = i + 1
                while j < freeRects.count {
                    if GuillotineAllocator.tryMerge(&freeRects[i], freeRects[j]) {
                        freeRects.swapAt(j, freeRects.count - 1)
                        freeRects.removeLast()
                        changed = true
                        break outer
                    }
                    j += 1
                }
                i += 1
            }
        }
    }

    private static func tryMerge(_ a: inout Rect, _ b: Rect) -> Bool {
        // Horizontal merge: same y/h, abutting in x.
        if a.y == b.y && a.h == b.h {
            if a.x + a.w == b.x {
                a.w += b.w
                return true
            }
            if b.x + b.w == a.x {
                a.x = b.x
                a.w += b.w
                return true
            }
        }
        // Vertical merge: same x/w, abutting in y.
        if a.x == b.x && a.w == b.w {
            if a.y + a.h == b.y {
                a.h += b.h
                return true
            }
            if b.y + b.h == a.y {
                a.y = b.y
                a.h += b.h
                return true
            }
        }
        return false
    }
}

/// A multi-page atlas over guillotine pages for small paint/decoration nodes.
/// Allocations too large for a page are rejected (the caller falls back to a
/// dedicated texture).
struct TextureAtlas {
    struct Allocation: Equatable {
        var page: Int
        var x: UInt32
        var y: UInt32
        var w: UInt32
        var h: UInt32
    }

    let pageSize: UInt32
    private var pages: [GuillotineAllocator]

    init(pageSize: UInt32) {
        self.pageSize = pageSize
        pages = []
    }

    var pageCount: Int { pages.count }

    mutating func allocate(w: UInt32, h: UInt32) -> Allocation? {
        if w == 0 || h == 0 || w > pageSize || h > pageSize { return nil }
        for i in pages.indices {
            if let p = pages[i].allocate(w: w, h: h) {
                return Allocation(page: i, x: p.x, y: p.y, w: w, h: h)
            }
        }
        var page = GuillotineAllocator(width: pageSize, height: pageSize)
        guard let p = page.allocate(w: w, h: h) else { return nil }
        pages.append(page)
        return Allocation(page: pages.count - 1, x: p.x, y: p.y, w: w, h: h)
    }

    mutating func free(_ a: Allocation) {
        guard a.page < pages.count else { return }
        pages[a.page].free(x: a.x, y: a.y, w: a.w, h: a.h)
    }
}

/// The ownership namespace is part of registry identity. Renderer allocations
/// and client surface IDs are independent counters and routinely share the same
/// raw value; storing them under a bare UInt64 lets one replace the other.
enum TextureRegistryKey: Equatable, Hashable {
    case renderer(UInt64)
    case clientSurface(UInt64)
}

/// Maps namespaced texture handles to sampleable Skia images with
/// content-revision reuse + refcounting. Reference type; one per renderer.
/// The render actor owns all entries and clears them before Graphite teardown.
@safe final class TextureRegistry {
    /// Owns its C++ RAII image value for the entry's registry lifetime.
    @safe struct Entry {
        var image: nucleus.skia.Image
        var width: Int32
        var height: Int32
        var contentRevision: UInt64
        var refcount: Int
        /// Whether sampling the image yields colors beyond sRGB.
        var extendedRange: Bool
    }

    private var entries: [TextureRegistryKey: Entry] = [:]
    private var nextRendererHandle: UInt64 = 1  // 0 is the invalid sentinel

    var count: Int { entries.count }

    /// Drop every registered texture. GPU-backed images reference their Graphite
    /// context, so the renderer must `clear()` (or release all handles) before the
    /// context is destroyed — destroying a backend-texture image after its device
    /// is gone faults.
    func clear() { entries.removeAll(keepingCapacity: true) }

    /// Allocate a fresh non-zero handle (u64 wrap, skipping 0).
    func allocRendererHandle() -> UInt64 {
        let h = nextRendererHandle
        nextRendererHandle &+= 1
        if nextRendererHandle == 0 { nextRendererHandle = 1 }
        return h
    }

    /// Register (or replace) `key`'s texture at `contentRevision`, refcount 1.
    func register(
        key: TextureRegistryKey,
        image: nucleus.skia.Image,
        width: Int32,
        height: Int32,
        contentRevision: UInt64,
        extendedRange: Bool = false
    ) {
        unsafe entries[key] = Entry(
            image: image, width: width, height: height,
            contentRevision: contentRevision, refcount: 1,
            extendedRange: extendedRange || image.isExtendedRange())
    }

    /// Replace `key`'s image with `image`, a new view of the same pixels,
    /// keeping its size and references.
    func replaceImage(
        _ key: TextureRegistryKey, with image: nucleus.skia.Image, contentRevision: UInt64,
        extendedRange: Bool
    ) {
        guard var entry = entries[key] else { return }
        unsafe entry.image = image
        entry.contentRevision = contentRevision
        entry.extendedRange = unsafe extendedRange || image.isExtendedRange()
        entries[key] = entry
    }

    /// Whether sampling `key` yields colors beyond sRGB.
    func isExtendedRange(_ key: TextureRegistryKey) -> Bool {
        entries[key]?.extendedRange ?? false
    }

    /// The revision of `key`'s content, or nil if not registered.
    func contentRevision(_ key: TextureRegistryKey) -> UInt64? { entries[key]?.contentRevision }

    /// The image to sample for `key`, or nil if not registered.
    func resolve(_ key: TextureRegistryKey) -> nucleus.skia.Image? { unsafe entries[key]?.image }

    /// The pixel size registered for `key`.
    func size(_ key: TextureRegistryKey) -> (width: Int32, height: Int32)? {
        guard let e = entries[key] else { return nil }
        return (e.width, e.height)
    }

    /// True when `key` is unregistered or its content predates `revision` — a
    /// producer uses this to skip re-upload of unchanged content.
    func needsUpdate(_ key: TextureRegistryKey, revision: UInt64) -> Bool {
        guard let e = entries[key] else { return true }
        return e.contentRevision < revision
    }

    func retain(_ key: TextureRegistryKey) { entries[key]?.refcount += 1 }

    /// Decrement the refcount; evict (and return true) at zero.
    @discardableResult
    func release(_ key: TextureRegistryKey) -> Bool {
        guard var e = entries[key] else { return false }
        e.refcount -= 1
        if e.refcount <= 0 {
            entries[key] = nil
            return true
        }
        entries[key] = e
        return false
    }
}
