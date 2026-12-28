/// Images that one submission after another uses, each kept until none of the
/// last `CompositionRetention.heldFrames` did, or until memory is short.
package struct KeptImages<Key, Image> {
    private struct Entry {
        let key: Key
        let image: Image
        /// Its place in the storage.
        let hold: ImageStorage.Hold
        /// Whether the submission being made uses it.
        var isUsed = true
        /// How many submissions in a row did not.
        var unused = 0
    }

    private var entries: [Entry] = []

    package init() {}

    /// The first image that `fits`, for the submission being made to use.
    package mutating func use(
        where fits: (_ key: Key, _ image: Image, _ isUsed: Bool) -> Bool
    ) -> Image? {
        guard
            let index = entries.firstIndex(where: { fits($0.key, $0.image, $0.isUsed) })
        else { return nil }
        entries[index].isUsed = true
        entries[index].hold.read()
        return entries[index].image
    }

    /// Keep `image`, which the submission being made uses.
    package mutating func add(_ image: Image, for key: Key, _ hold: ImageStorage.Hold) {
        entries.append(Entry(key: key, image: image, hold: hold))
    }

    /// The submission being made was given to the device, or came to nothing.
    package mutating func settle(submitted: Bool, isShort: Bool) {
        for index in entries.indices where submitted {
            entries[index].unused = entries[index].isUsed ? 0 : entries[index].unused + 1
        }
        entries.removeAll {
            !$0.isUsed && (isShort || $0.unused >= CompositionRetention.heldFrames)
        }
        for index in entries.indices { entries[index].isUsed = false }
    }

    package mutating func removeAll() { entries.removeAll() }
}

extension KeptImages where Key == CompositionFormat {
    /// An image that the submission being made draws into and reads for one
    /// purpose alone, with the pixels of `format` or more. Nil when there is no
    /// room for it. A new one is a little larger, so that what grows step by
    /// step does not take another each time.
    package mutating func scratch(
        _ format: CompositionFormat, longestSide: Int32, in storage: ImageStorage,
        make: (CompositionFormat) -> MadeImage<Image>
    ) -> Image? {
        let kept = use { known, _, isUsed in
            !isUsed && known.range == format.range && known.width >= format.width
                && known.height >= format.height
        }
        if let kept { return kept }
        func rounded(_ length: Int32) -> Int32 {
            max(length, min((length + 63) & ~63, longestSide))
        }
        let size = CompositionFormat(
            width: rounded(format.width), height: rounded(format.height), range: format.range)
        let made = storage.make(.scratch, bytes: size.bytes, need: .required) { make(size) }
        guard let (image, lease) = made.image else { return nil }
        add(image, for: size, ImageStorage.Hold(lease, in: storage))
        return image
    }
}
