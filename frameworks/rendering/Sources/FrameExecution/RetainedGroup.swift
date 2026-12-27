package import FramePlanning
internal import NucleusGraphics
internal import RenderModel

/// One image per device that keeps the stationary stack beneath what changes,
/// so that a repair draws only what moved. It is optional: no frame needs it,
/// and nothing a frame needs is given up for it.
///
/// `Image` is whatever a device draws compositions into. The group decides
/// when one is made, what of it can be read and when it goes.
package final class RetainedGroup<Image> {
    /// The most bytes the image may take: enough for a single 3840 by 2160
    /// half-float surface.
    package static var budget: UInt64 { 64 * 1024 * 1024 }

    /// What the image shows. A frame of another key reads nothing it holds.
    private struct Key: Equatable {
        let prefix: FrameComposition.Prefix
        let target: RenderTarget
        let output: FrameOutput?
        let format: CompositionFormat
        let device: UInt64
        let lock: UInt64
        let clients: [UInt64: UInt64]

        init?(_ frame: PreparedFrame, hasPendingAcquire: (UInt64) -> Bool) {
            guard let prefix = frame.prefix, !frame.isDirect, frame.cover == nil,
                !frame.damage.full, !frame.damage.repair.isEmpty
            else { return nil }
            var clients: [UInt64: UInt64] = [:]
            for id in prefix.clients {
                guard let revision = frame.generations.clients[id] ?? nil, !hasPendingAcquire(id)
                else { return nil }
                clients[id] = revision
            }
            self.clients = clients
            self.prefix = prefix
            target = frame.target
            output = frame.generations.output
            format = frame.compositionFormat
            device = frame.generations.device
            lock = frame.generations.lock
        }
    }

    private struct Held {
        let image: Image
        let output: UInt64
        let format: CompositionFormat
        /// How many of the device's frames in a row had no use for it.
        var unneededFrames = 0
    }

    private var held: Held?
    private var key: Key?
    /// Where the image shows the stack of `key`.
    private var valid = Region()
    /// Where it will once the recording being made is submitted.
    private var pending: Region?

    package init() {}

    /// Let go of the image; `output` limits that to the output it is for.
    package func discard(output: UInt64? = nil) {
        if let output, held?.output != output { return }
        held = nil
        key = nil
        valid = Region()
        pending = nil
    }

    /// What became of the recording that wrote the image. A planned write
    /// makes no pixel readable by a later recording until it is submitted,
    /// and a discarded one may have overwritten pixels held before.
    package func settle(submitted: Bool) {
        guard let pending else { return }
        valid = submitted ? pending : Region()
        self.pending = nil
    }

    /// How `frame` uses the image: what it still draws of the stationary
    /// stack, and the rest over that. Nil where the frame is better drawn
    /// whole, or `make` can make no image. `hasPendingAcquire` says whether a
    /// client's content still waits for its producer, which the image could
    /// not outlive.
    package func prepare(
        _ frame: PreparedFrame, hasPendingAcquire: (UInt64) -> Bool,
        make: (CompositionFormat) -> Image?
    ) -> (work: FrameComposition.Group, image: Image)? {
        if let key, key.lock != frame.generations.lock || key.device != frame.generations.device {
            discard()
        }
        let output = frame.composition.output
        let format = frame.compositionFormat
        // Outputs never evict each other's image in turn. It ages with the
        // device's frames instead, so an idle output yields it.
        guard held == nil || held?.output == frame.outputID, output.width > 0, output.height > 0,
            output.pixelCount <= Self.budget / format.range.bytesPerPixel,
            let next = Key(frame, hasPendingAcquire: hasPendingAcquire)
        else {
            if held != nil {
                held?.unneededFrames += 1
                if held?.unneededFrames == CompositionRetention.heldFrames { discard() }
            }
            return nil
        }
        if held?.format != format {
            discard()
            held = make(format).map { Held(image: $0, output: frame.outputID, format: format) }
        }
        guard let image = held?.image else { return nil }
        if key != next {
            key = next
            valid = Region()
        }
        held?.unneededFrames = 0
        let group = FrameComposition.Group(
            next.prefix, of: frame.plan, output: output, repair: frame.damage.repair,
            valid: valid, paints: frame.content.paints)
        pending = group.valid
        return (group, image)
    }
}
