package import FramePlanning
internal import NucleusGraphics
internal import NucleusRendering
internal import RenderModel

/// One output's next frame while it is prepared: everything its preparation
/// reads, and the output's hold on the frame. `draft` asks nothing of the
/// renderer, so it runs on any thread while the renderer goes on.
///
/// The frame has taken its output's damage. What changes from then on is
/// damage for the frame after it, so a newer scene, another output or a
/// slower thread never cancels it.
package struct FrameClaim: Sendable {
    let id: UInt64
    package let request: FramePlanRequest
    let scene: CompiledView
    let resourceHost: SwiftResourceHost
    let output: FrameOutput
    let device: UInt64
    /// The first content generation given out after the claim.
    package let nextContentGeneration: UInt64
    /// Whether the output owes a frame that changes nothing it shows.
    package let isForced: Bool
    /// Whether the display may show a client's buffer under the frame.
    package let scansOut: Bool
    /// The copies that asked for a frame before the claim.
    let copies: [UInt64]

    package var outputID: UInt64 { request.target.outputId }

    /// Prepare the frame as far as it goes without its renderer.
    package func draft() -> FrameDraft {
        FrameDraft(request, scene: scene, content: resourceHost)
    }
}

/// What starting an output's frame came to.
package enum FrameStart {
    /// The output takes no frame now, shows nothing new or shows a client's
    /// buffer.
    case reported(OutputFrameReport)
    /// The frame has yet to be prepared and completed.
    case claimed(FrameClaim)
}

/// The layers later scenes dropped, and those that lost their shadow. A
/// device can let go of what it keeps to draw them.
package struct DroppedLayers: Sendable, Equatable {
    package internal(set) var layers: Set<UInt64> = []
    package internal(set) var shadows: Set<UInt64> = []

    mutating func formUnion(_ other: DroppedLayers) {
        layers.formUnion(other.layers)
        shadows.formUnion(other.shadows)
    }
}

/// What an output's display shows, or shows once it accepts a frame.
package enum ShownContent: Sendable {
    /// The output's composition.
    case composition
    /// A client's buffer, with nothing over it.
    case client(UInt64)
    /// A client's buffer around what a frame drew over it, which no one image
    /// holds.
    case covered(ShownCover)
}

/// What a display shows over a client's buffer, and the frame it was part of.
package struct ShownCover: Sendable {
    let cover: ClientCover
    let layers: [LayerAppearance: DrawnAppearance]
    let contentRange: ContentRange
    let colorPipeline: OutputColorPipeline?

    package init(_ cover: ClientCover, of frame: PreparedFrame) {
        self.cover = cover
        layers = frame.plan.drawn
        contentRange = frame.contentRange
        colorPipeline = frame.generations.output?.colorPipeline
    }

    /// What `frame` changes of the output; nil where its cover must be drawn
    /// again. A client that changes only where its cover hides it leaves the
    /// cover as it is.
    package func damage(to frame: PreparedFrame, under cover: ClientCover) -> FrameDamage? {
        guard cover == self.cover, frame.contentRange == contentRange,
            frame.generations.output?.colorPipeline == colorPipeline
        else { return nil }
        let damage = frame.plan.damage(since: layers, preservesContents: true)
        guard !damage.full else { return nil }
        if damage.repair.intersection(cover.composed).isEmpty { return damage }
        guard let client = frame.plan.clientDraws.first?.view, let layer = client.layerID,
            !client.backdropInput, client.visible.intersection(cover.composed).isEmpty
        else { return nil }
        let hidden = LayerAppearance(layer: layer)
        let above = FrameDamage.plan(
            drawn: frame.plan.drawn.filter { $0.key != hidden },
            previous: layers.filter { $0.key != hidden },
            backdrops: frame.plan.resourceSummary.backdrops, forceFull: false,
            width: frame.plan.frame.width, height: frame.plan.frame.height)
        return above.repair.intersection(cover.composed).isEmpty ? damage : nil
    }
}

/// A frame drawn and submitted, on which its output's display decides.
package struct ComposedFrame: Sendable {
    package let frame: RecordedFrame
    /// The copies drawn with the frame, by id.
    package let copies: [UInt64]
    /// The frame's damage in output pixels; nil for all of it.
    let damage: [FrameCopyRegion]?
    /// When each client surface the frame drew was committed.
    let commits: [UInt64: ContinuousClock.Instant]

    package init(
        frame: RecordedFrame, copies: [UInt64], damage: [FrameCopyRegion]?,
        commits: [UInt64: ContinuousClock.Instant]
    ) {
        self.frame = frame
        self.copies = copies
        self.damage = damage
        self.commits = commits
    }
}
