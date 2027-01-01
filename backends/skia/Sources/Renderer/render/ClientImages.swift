internal import FrameExecution
import BitmeadowGraphics

/// What each client surface shows, but for the pixels: the device keeps those,
/// made from what clients lend or upload, and a composer samples them there.
/// The record lasts as long as they do, whatever draws them.
final class ClientImages {
    private struct Entry {
        var stored: CompositionFormat
        var revision: UInt64
        var isConverted: Bool
    }

    private var entries: [UInt64: Entry] = [:]

    /// `surface` shows an image of the format `stored` from now on, as content
    /// no earlier `revision` named. `isConverted` says that its client
    /// declared a space other than sRGB for it, whose colors may lie beyond
    /// sRGB whatever stores them.
    func show(
        _ stored: CompositionFormat, on surface: UInt64, revision: UInt64, isConverted: Bool
    ) {
        entries[surface] = Entry(stored: stored, revision: revision, isConverted: isConverted)
    }

    /// The client of `surface` declared another space for what it shows.
    func reread(_ surface: UInt64, revision: UInt64, isConverted: Bool) {
        entries[surface]?.revision = revision
        entries[surface]?.isConverted = isConverted
    }

    /// The size of what `surface` shows, and the colors that sampling it yields.
    func format(of surface: UInt64) -> CompositionFormat? {
        guard let entry = entries[surface] else { return nil }
        var format = entry.stored
        if entry.isConverted { format.range = .extended }
        return format
    }

    func revision(of surface: UInt64) -> UInt64? { entries[surface]?.revision }

    func release(_ surface: UInt64) { entries[surface] = nil }

    func removeAll() { entries.removeAll() }
}
