package import FramePlanning
package import NucleusGraphics

/// The size and colors of an image that holds a composition.
package struct CompositionFormat: Sendable, Equatable {
    package var width: Int32
    package var height: Int32
    package var range: ContentRange

    package init(width: Int32, height: Int32, range: ContentRange) {
        self.width = width
        self.height = height
        self.range = range
    }

    package var bytes: UInt64 { imageBytes(width, height, range) }
}

/// How long an image outlasts the frames that need it.
package enum CompositionRetention {
    /// How many frames in a row that could do without an image still use it.
    /// Getting it back costs a full draw.
    package static let heldFrames = 60
}

/// What holds each output's composition, and which frame it is of: an image
/// the output keeps, or the display's own images, drawn into directly.
///
/// `Image` is whatever a device draws compositions into. The store decides
/// when one is made, built on or let go. It belongs to one device context,
/// which its images do not outlive.
package final class CompositionStore<Image> {
    /// Where a frame is drawn.
    package enum Destination {
        /// Into the display's image itself. The output keeps no other.
        case target
        /// Into the image the output keeps, from which the display's is made.
        case kept(Image)
    }

    private struct Output {
        /// Nil while the display's images hold the composition.
        var image: Image?
        /// The storage of `image`.
        var lease: ImageStorage.Lease?
        var format: CompositionFormat?
        /// Whether every pixel is of the frame drawn last.
        var isIntact = false
        /// How many frames in a row could have done without the image.
        var unneededFrames = 0
        /// Whether the recording being made draws into the composition.
        var isRecorded = false
        /// The layers of the frame the display accepted last, and of the one
        /// it still decides on.
        var accepted: [LayerAppearance: DrawnAppearance]?
        var submitted: [LayerAppearance: DrawnAppearance]?
        /// What was last known to change, by a count no two changes share.
        var generation: UInt64 = 0

        var isHeld: Bool { image != nil && unneededFrames < CompositionRetention.heldFrames }
    }

    private let storage: ImageStorage
    private var outputs: [UInt64: Output] = [:]
    private var changes: UInt64 = 0

    package init(storage: ImageStorage) { self.storage = storage }

    // MARK: - What a composition holds

    /// What `output`'s composition holds for its next frame to build on.
    package func history(of output: UInt64) -> CompositionHistory {
        guard let known = outputs[output] else { return CompositionHistory() }
        var history = CompositionHistory(generation: known.generation)
        history.layers = known.accepted
        history.isKept = known.image != nil
        history.isHeld = known.isHeld && !storage.isShort
        history.format = known.format
        history.isIntact = known.isIntact
        return history
    }

    package func generation(of output: UInt64) -> UInt64 { outputs[output]?.generation ?? 0 }

    /// The image that holds all of what `output` shows, if it keeps one, for
    /// the recording being made to read.
    package func shown(by output: UInt64) -> (image: Image, format: CompositionFormat)? {
        guard let known = outputs[output], known.isIntact, let image = known.image,
            let lease = known.lease, let format = known.format
        else { return nil }
        storage.read(lease)
        return (image, format)
    }

    /// Whether `output`'s last frame was drawn into the display's image.
    package func drawsDirectly(_ output: UInt64) -> Bool {
        outputs[output].map { $0.image == nil && $0.format != nil } ?? false
    }

    // MARK: - Drawing a frame

    /// Settle where `frame` is drawn. `make` makes an image where the output
    /// keeps none that fits. Nil when it cannot, when no memory is left for
    /// one, or when the frame repairs pixels that nothing holds any more.
    /// What the output holds then stays, unless it took the room an image of
    /// another format needs.
    package func begin(
        _ frame: PreparedFrame, make: (CompositionFormat) -> MadeImage<Image>
    ) -> Destination? {
        func made(_ format: CompositionFormat) -> MadeImage<
            (image: Image, lease: ImageStorage.Lease)
        > {
            storage.make(.composition, bytes: format.bytes, need: .required) { make(format) }
        }
        // Neither image is asked for anything it held.
        if frame.isDirect, frame.cover != nil { return .target }
        let format = frame.compositionFormat
        var output = outputs[frame.outputID] ?? Output()
        let isKept = output.format == format && (frame.isDirect || output.image != nil)
        guard isKept && output.isIntact || frame.damage.full || frame.cover != nil else {
            return nil
        }
        if frame.isDirect {
            if let lease = output.lease.take() { storage.release(lease) }
            output.image = nil
        } else if !isKept {
            var new = made(format)
            if case .unavailable = new, output.lease != nil {
                // Both do not fit, and this frame draws every pixel, so the
                // image it replaces goes first. While the device still reads
                // that one, only a later frame finds the room.
                dropImage(of: frame.outputID)
                output = outputs[frame.outputID] ?? Output()
                new = made(format)
            }
            guard case .made(let new) = new else { return nil }
            if let old = output.lease { storage.release(old) }
            output.image = new.image
            output.lease = new.lease
            output.unneededFrames = 0
        } else if let lease = output.lease {
            storage.read(lease)
        }
        if !isKept { output.isIntact = false }
        output.format = format
        output.isRecorded = true
        output.unneededFrames = frame.needsComposition ? 0 : output.unneededFrames + 1
        let destination = output.image.map { Destination.kept($0) } ?? .target
        outputs[frame.outputID] = output
        return destination
    }

    /// The recording draws every pixel of the composition begun for `output`.
    package func drewWhole(_ output: UInt64) {
        if outputs[output]?.isRecorded == true { outputs[output]?.isIntact = true }
    }

    /// What became of the recording that drew what was begun. One that is
    /// discarded filled nothing, so those compositions are drawn whole next.
    package func settle(submitted: Bool) {
        for id in outputs.keys where outputs[id]?.isRecorded == true {
            outputs[id]?.isRecorded = false
            if !submitted { invalidate(id) }
        }
    }

    // MARK: - What became of a frame

    /// The device took a frame of `layers`, which the display has yet to
    /// accept.
    package func submitted(_ layers: [LayerAppearance: DrawnAppearance], to output: UInt64) {
        outputs[output, default: Output()].submitted = layers
        noteChange(output)
    }

    /// The display accepted the frame submitted last. Only now does the next
    /// one's damage compare against its layers.
    package func accept(_ output: UInt64) {
        guard let submitted = outputs[output]?.submitted.take() else { return }
        outputs[output]?.accepted = submitted
        noteChange(output)
    }

    /// The display never showed the frame submitted last, whose pixels may
    /// have overwritten the composition. Comparing the next frame to the
    /// accepted layers alone could prove a change undone that is still there.
    package func refuse(_ output: UInt64) {
        outputs[output]?.submitted = nil
        invalidate(output)
    }

    /// `frame` draws nothing new, so the output shows it already.
    package func adoptUnchanged(_ frame: PreparedFrame) {
        outputs[frame.outputID, default: Output()].accepted = frame.plan.drawn
        noteChange(frame.outputID)
    }

    /// Let go of all that is held for `output`, which is gone.
    package func forget(_ output: UInt64) {
        if let lease = outputs.removeValue(forKey: output)?.lease { storage.release(lease) }
    }

    package func removeAll() {
        for output in Array(outputs.keys) { forget(output) }
    }

    /// Let go of the image `output` keeps. Its next frame is drawn whole.
    private func dropImage(of output: UInt64) {
        if let lease = outputs[output]?.lease.take() { storage.release(lease) }
        outputs[output]?.image = nil
        outputs[output]?.format = nil
        invalidate(output)
    }

    private func invalidate(_ output: UInt64) {
        outputs[output]?.isIntact = false
        noteChange(output)
    }

    private func noteChange(_ output: UInt64) {
        changes &+= 1
        outputs[output, default: Output()].generation = changes
    }
}
