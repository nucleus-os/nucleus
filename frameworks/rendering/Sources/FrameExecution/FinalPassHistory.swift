import FramePlanning
package import RenderModel

/// What each image of an output's pool lacks of its composition, as a bounded
/// region, however long the image stays reserved. An absent slot needs a full
/// draw.
package final class FinalPassHistory {
    /// How the pixels the images hold were made from the composition.
    private enum Conversion: Equatable {
        case none
        case pipeline(OutputColorPipeline)
    }

    private var conversion: Conversion?
    private var pending: [ObjectIdentifier: Region] = [:]

    package init() {}

    package struct Target {
        fileprivate let history: FinalPassHistory
        fileprivate let slot: ObjectIdentifier

        /// Consume the old contents before recording. Only a successful
        /// submission makes the new contents reusable.
        package func begin(pipeline: OutputColorPipeline?, damage: Region?) -> Region? {
            let conversion = pipeline.map(Conversion.pipeline) ?? .none
            guard conversion == history.conversion, let damage else {
                history.invalidate()
                history.conversion = conversion
                return nil
            }
            if !damage.isEmpty {
                for id in history.pending.keys {
                    history.pending[id] = history.pending[id]?.union(damage).bounded(
                        to: FrameDamage.maximumRectangles)
                }
            }
            guard let repair = history.pending.removeValue(forKey: slot) else { return nil }
            // A forced present still needs a real render submission to
            // signal the display fence, even on an already current image.
            return repair.isEmpty
                ? Region(RegionRect(x: 0, y: 0, width: 1, height: 1)) : repair
        }

        /// Draw only `area` into the image, whatever it held. What the pool's
        /// images hold is not known afterwards.
        package func beginCover(_ area: Region) -> Region {
            history.invalidate()
            return area
        }

        package func submitted() {
            if history.conversion != nil { history.pending[slot] = Region() }
        }
    }

    package func target(for slot: AnyObject) -> Target {
        Target(history: self, slot: ObjectIdentifier(slot))
    }

    package func invalidate() {
        conversion = nil
        pending.removeAll(keepingCapacity: true)
    }

    /// Forget an image that leaves the pool, before another can take its
    /// identity.
    package func forget(_ slot: AnyObject) { pending[ObjectIdentifier(slot)] = nil }
}
