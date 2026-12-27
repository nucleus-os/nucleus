#if os(Linux) || os(Android) || os(Windows)
import FrameExecution

/// Images that one submission after another uses, each kept until none of the
/// last `CompositionRetention.heldFrames` did, or until memory is short.
struct KeptImages<Key> {
    private struct Entry {
        let key: Key
        let image: CompositionImage
        /// Its place in the storage.
        let hold: ImageStorage.Hold
        /// Whether the submission being made uses it.
        var isUsed = true
        /// How many submissions in a row did not.
        var unused = 0
    }

    private var entries: [Entry] = []

    /// The first image that `fits`, for the submission being made to use.
    mutating func use(
        where fits: (_ key: Key, _ image: CompositionImage, _ isUsed: Bool) -> Bool
    ) -> CompositionImage? {
        guard
            let index = entries.firstIndex(where: { fits($0.key, $0.image, $0.isUsed) })
        else { return nil }
        entries[index].isUsed = true
        entries[index].hold.read()
        return entries[index].image
    }

    /// Keep `image`, which the submission being made uses.
    mutating func add(_ image: CompositionImage, for key: Key, _ hold: ImageStorage.Hold) {
        entries.append(Entry(key: key, image: image, hold: hold))
    }

    /// The submission being made was given to the device, or came to nothing.
    mutating func settle(submitted: Bool, isShort: Bool) {
        for index in entries.indices where submitted {
            entries[index].unused = entries[index].isUsed ? 0 : entries[index].unused + 1
        }
        entries.removeAll {
            !$0.isUsed && (isShort || $0.unused >= CompositionRetention.heldFrames)
        }
        for index in entries.indices { entries[index].isUsed = false }
    }

    mutating func removeAll() { entries.removeAll() }
}
#endif
