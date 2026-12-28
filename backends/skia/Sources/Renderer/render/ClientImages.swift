internal import FrameExecution
import NucleusGraphics
import SkiaGraphiteBridge

/// What each client surface shows, as an image to sample. The device owns the
/// textures behind them, made from what clients lend or upload, and retires
/// each at the last submission that may read it. The images go before the
/// Graphite context that wrapped them.
@safe final class ClientImages {
    @safe private struct Entry {
        let image: nucleus.skia.Image
        let revision: UInt64
        let isExtendedRange: Bool
    }

    private var entries: [UInt64: Entry] = [:]

    /// `surface` shows `image` from now on, as content no earlier `revision`
    /// named. `isExtendedRange` says that sampling it yields colors beyond
    /// sRGB, though its storage alone does not tell.
    func show(
        _ image: nucleus.skia.Image, on surface: UInt64, revision: UInt64,
        isExtendedRange: Bool = false
    ) {
        entries[surface] = unsafe Entry(
            image: image, revision: revision,
            isExtendedRange: isExtendedRange || image.isExtendedRange())
    }

    func image(of surface: UInt64) -> nucleus.skia.Image? { unsafe entries[surface]?.image }

    /// The size of what `surface` shows, and the colors that sampling it yields.
    func format(of surface: UInt64) -> CompositionFormat? {
        guard let entry = entries[surface], unsafe entry.image.isValid() else { return nil }
        return unsafe CompositionFormat(
            width: entry.image.width(), height: entry.image.height(),
            range: entry.isExtendedRange ? .extended : .standard)
    }

    func revision(of surface: UInt64) -> UInt64? { entries[surface]?.revision }

    func isExtendedRange(_ surface: UInt64) -> Bool { entries[surface]?.isExtendedRange ?? false }

    func release(_ surface: UInt64) { entries[surface] = nil }

    func removeAll() { entries.removeAll() }
}
