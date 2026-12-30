package import FramePlanning
import TimeConversion

package struct RenderFrameTimings: Sendable, Equatable {
    package var planNs: UInt64 = 0
    package var resourceSummaryNs: UInt64 = 0
    package var resolveNs: UInt64 = 0
    package var paintingNs: UInt64 = 0
    package var accumulatorNs: UInt64 = 0
    package var damageNs: UInt64 = 0
    package var compositeNs: UInt64 = 0
    package var blitNs: UInt64 = 0
    package var frameSnapNs: UInt64 = 0
    package var submitNs: UInt64 = 0
    /// What `submitNs` went to. Nil unless the composer measured it.
    package var submission: ComposerSubmissionTimings?
    package var totalNs: UInt64 = 0

    package init() {}
}

/// Elapsed host time in the stages of one submission that a composer records
/// itself.
package struct ComposerSubmissionTimings: Sendable, Equatable {
    /// Finding the images and pipelines it draws with.
    package var resolveNs: UInt64
    /// Finding room for its data, which lets go of what completed submissions
    /// kept.
    package var retireNs: UInt64
    /// Writing its records and pixels to memory that the device reads.
    package var writeNs: UInt64
    /// Recording its commands.
    package var encodeNs: UInt64
    /// Inside the call that gives it to the queue.
    package var queueCallNs: UInt64

    package init(
        resolveNs: UInt64, retireNs: UInt64, writeNs: UInt64, encodeNs: UInt64, queueCallNs: UInt64
    ) {
        self.resolveNs = resolveNs
        self.retireNs = retireNs
        self.writeNs = writeNs
        self.encodeNs = encodeNs
        self.queueCallNs = queueCallNs
    }
}

/// One render pass of a frame's submission: the area it covered and how long
/// the GPU spent on it once the pass before it was done.
package struct RenderPassTime: Sendable, Equatable {
    package let context: UInt64
    /// Graphite's recording of it; nil for one that a composer recorded.
    package let recording: UInt64?
    package let serial: UInt64
    /// Counts the passes of the submission from 1.
    package let pass: UInt32
    package let resource: UInt64
    package var width: UInt32
    package var height: UInt32
    package var elapsedNs: UInt64

    package init(
        context: UInt64, recording: UInt64?, serial: UInt64, pass: UInt32, resource: UInt64,
        width: UInt32, height: UInt32, elapsedNs: UInt64
    ) {
        self.context = context
        self.recording = recording
        self.serial = serial
        self.pass = pass
        self.resource = resource
        self.width = width
        self.height = height
        self.elapsedNs = elapsedNs
    }
}

/// How long the GPU drew one submission, as far as that was measured.
package struct SubmissionTime: Sendable, Equatable {
    /// Nil where nothing measured all of it.
    package var gpuNanoseconds: UInt64?
    /// How much of that a composer spent on having what its painter filled
    /// ready to be sampled. Nil where that was nothing, or the passes were not
    /// timed.
    package var handoffNanoseconds: UInt64?
    /// In the order they were drawn; empty where they were not timed.
    package var passes: [RenderPassTime]

    package init(gpuNanoseconds: UInt64? = nil, passes: [RenderPassTime] = []) {
        self.gpuNanoseconds = gpuNanoseconds
        self.passes = passes
    }
}

/// Surface lifetimes bound to the frame's destinations when observing
/// Vulkan passes. Zero means no binding. Copies have independent owners.
package struct FrameAttachments: Sendable, Equatable {
    package var composition: UInt64
    package var target: UInt64
    package var pointerBlend: UInt64
    package var retained: UInt64
    package var filtered: UInt64

    package init(
        composition: UInt64 = 0, target: UInt64 = 0, pointerBlend: UInt64 = 0,
        retained: UInt64 = 0, filtered: UInt64 = 0
    ) {
        self.filtered = filtered
        self.composition = composition
        self.target = target
        self.pointerBlend = pointerBlend
        self.retained = retained
    }
}

package struct RenderFrameTelemetry: Sendable, Equatable {
    package var attachments: FrameAttachments?
    package var contextID: UInt64 = 0
    package var outputID: UInt64 = 0
    package var frameSerial: UInt64 = 0
    /// The operations of the whole plan, and those the frame drew.
    package var operationCount: UInt64 = 0
    package var planning = FramePlan.Work()
    package var resourceLookups = 0
    package var damageComparisons = 0
    package var repairCandidates = 0
    package var drawnOperationCount: UInt64 = 0
    package var clearPixels: UInt64 = 0
    package var drawPixels: UInt64 = 0
    package var skippedDrawPixels: UInt64 = 0
    /// Those of `drawPixels` whose shadow was worked out.
    package var shadowPixels: UInt64 = 0
    package var groupReadPixels: UInt64 = 0
    package var groupWritePixels: UInt64 = 0
    package var groupBytes: UInt64 = 0
    /// The passes that composed the frame and took it to its target and
    /// copies, and their logical intermediate coverage in bytes.
    package var passCount: UInt64 = 0
    package var intermediateBytes: UInt64 = 0
    package var referencedSurfaceCount: UInt64 = 0
    package var uniqueTextureCount: UInt64 = 0
    package var paintRequestCount: UInt64 = 0
    package var backdropBlurRegionCount: UInt64 = 0
    /// Source footprint of the material filters run this frame, including halos.
    package var materialReadPixels: UInt64 = 0
    package var changedSurfaceCount: UInt64 = 0
    package var damageRectCount: UInt64 = 0
    package var damagePixelCount: UInt64 = 0
    /// Logical coverage of the acquired output image. Actual device traffic
    /// depends on the texture and the GPU's tile size and compression.
    package var targetPixelCount: UInt64 = 0
    package var directTarget = false
    package var fullDamage: Bool = false
    package var paintRepaintCount: UInt64 = 0
    package var glyphCount: UInt64 = 0
    package var glyphMissCount: UInt64 = 0
    package var partialPaintRepaintCount: UInt64 = 0
    /// Paintings drawn where they are shown, with no texture of their own.
    package var paintInPlaceCount: UInt64 = 0
    package var fullPaintRepaintCount: UInt64 = 0
    package var oldestCommitToRenderNs: UInt64 = 0
    package var clientCommitToRenderNs: [UInt64] = []
    package var acquireTargetNs: UInt64 = 0
    package var treeSnapshotNs: UInt64 = 0
    package var recordNs: UInt64 = 0
    package var backendFinalizeNs: UInt64 = 0
    /// From the start of recording until the frame went to its display.
    package var recordToOfferNs: UInt64 = 0
    /// Pipelines the device compiled while the frame was recorded, which the
    /// frame waited on.
    package var compiledPipelines: UInt64 = 0
    package var timings = RenderFrameTimings()

    package init() {}
}

/// Client upload counters.
package struct ClientUploadStats: Sendable, Equatable {
    package var enqueued: UInt64 = 0
    /// Uploads replaced by a newer one before a frame transferred them.
    package var coalesced: UInt64 = 0
    package var uploaded: UInt64 = 0
    /// Uploads refused, and uploads whose submission failed and that wait
    /// for the next frame.
    package var failed: UInt64 = 0
    /// Bytes of the uploads waiting for a frame.
    package var pendingBytes: UInt64 = 0
    /// Bytes the submitted transfers copied into textures.
    package var stagedBytes: UInt64 = 0

    package init() {}
}

package func elapsedNanoseconds(
    _ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant
) -> UInt64 {
    saturatingNanoseconds(start.duration(to: end))
}
