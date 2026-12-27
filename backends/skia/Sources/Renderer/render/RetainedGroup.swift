internal import FramePlanning
internal import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge

/// One working image per device. The recorder owns all its reads and
/// writes in queue order, just as it owns the output accumulators. Skia
/// retains the backing for submitted uses even after the owner drops it.
final class RetainedGroup {
    /// Enough for a single 3840 by 2160 half-float surface. Never evict
    /// required composition or client resources to admit an optional group.
    static let budget: UInt64 = 64 * 1024 * 1024

    struct Key: Equatable {
        let prefix: FrameComposition.Prefix
        let target: RenderTarget
        let topology: OutputTopology?
        let range: ContentRange
        let device: UInt64
        let lock: UInt64
        let clients: [UInt64: UInt64]

        init?(_ frame: PreparedFrame, resolver: any FrameResourceResolver) {
            guard let prefix = frame.prefix, !frame.isDirect, frame.cover == nil,
                !frame.damage.full, !frame.damage.repair.isEmpty
            else { return nil }
            var clients: [UInt64: UInt64] = [:]
            for id in prefix.clients {
                guard let revision = frame.generations.clients[id] ?? nil,
                    !resolver.hasPendingAcquire(forClientSurfaceID: id)
                else { return nil }
                clients[id] = revision
            }
            self.clients = clients
            self.prefix = prefix
            target = frame.target
            topology = frame.generations.topology
            range = frame.compositionRange
            device = frame.generations.device
            lock = frame.generations.lock
        }
    }

    private var image: OutputAccumulator?
    private var key: Key?
    private var valid = Region()
    private var pending: Region?

    func discard(output: UInt64? = nil) {
        if let output, image?.outputId != output { return }
        image = nil
        key = nil
        valid = Region()
        pending = nil
    }

    /// A planned write cannot make a pixel readable by a later recording
    /// until submission succeeds. A discarded write may have overwritten
    /// previously held pixels.
    func settle(submitted: Bool) {
        guard let pending else { return }
        valid = submitted ? pending : Region()
        self.pending = nil
    }

    func prepare(
        _ frame: PreparedFrame, recorder: nucleus.skia.Recorder,
        resolver: any FrameResourceResolver
    ) -> (work: FrameComposition.Group, image: OutputAccumulator)? {
        if let key, key.lock != frame.generations.lock || key.device != frame.generations.device {
            discard()
        }
        // Do not let alternating outputs continually evict each other.
        // Age on device activity so an idle output can yield its slot.
        let output = frame.composition.output
        let bytes: UInt64 = frame.compositionRange == .extended ? 8 : 4
        guard image == nil || image?.outputId == frame.outputID,
            output.width > 0, output.height > 0,
            UInt64(output.width) * UInt64(output.height) <= Self.budget / bytes,
            let next = Key(frame, resolver: resolver)
        else {
            if let image {
                image.noteFrame(needed: false)
                if !image.isHeld { discard() }
            }
            return nil
        }
        if image?.state.width != output.width
            || image?.state.height != output.height || image?.state.range != next.range
        {
            discard()
            image = unsafe OutputAccumulator.create(
                recorder: recorder, outputId: frame.outputID, width: output.width,
                height: output.height, range: next.range)
        }
        guard let image else { return nil }
        if key != next {
            key = next
            valid = Region()
        }
        image.noteFrame(needed: true)
        let group = FrameComposition.Group(
            next.prefix, of: frame.plan, output: output, repair: frame.damage.repair,
            valid: valid, paints: frame.content.paints)
        pending = group.valid
        return (group, image)
    }
}
