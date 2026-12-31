/// Opt-in observations for a known visual response. Capture the observer
/// with the publication, before the render executor can replace or reuse it.
/// A timestamp in the dispatched batch alone does not prove a visible effect.
package struct WindowFrameProbe: Sendable {
    @MainActor package static var capture: (@MainActor (UInt64, [UInt64]) -> Self?)?

    package struct ID: Sendable, Hashable {
        package let window: UInt64
        package let generation: UInt64
        package let serial: UInt64

        package init(window: UInt64, generation: UInt64, serial: UInt64) {
            self.window = window
            self.generation = generation
            self.serial = serial
        }
    }

    package enum Source: Sendable {
        case drawable, hardwareClock, estimated, receipt
    }

    package enum Refresh: Equatable, Sendable {
        case fixed(UInt64), variable, unknown
    }

    package struct Presentation: Sendable {
        package let time: UInt64
        package let source: Source
        package let output: UInt64?
        package let sequence: UInt64?
        package let refresh: Refresh
        /// Unknown when the host supplies no error bound.
        package let uncertainty: UInt64?

        package init(
            time: UInt64, source: Source, output: UInt64?, sequence: UInt64? = nil,
            refresh: Refresh, uncertainty: UInt64? = nil
        ) {
            self.time = time
            self.source = source
            self.output = output
            self.sequence = sequence
            self.refresh = refresh
            self.uncertainty = uncertainty
        }
    }

    /// Work recorded by the window renderer for this submission. The plan
    /// can contain more operations than the damaged region needs to draw.
    package struct Work: Sendable {
        package var compiled: UInt64 = 0
        package var sceneNs: UInt64 = 0
        package var compileNs: UInt64 = 0
        package var paintLookups: UInt64 = 0
        package var planned: UInt64 = 0
        package var reusedPlan = false
        package var visited: UInt64 = 0
        package var lowered: UInt64 = 0
        package var copied: UInt64 = 0
        package var rebound: UInt64 = 0
        package var coverage: UInt64 = 0
        package var lookups: UInt64 = 0
        package var compared: UInt64 = 0
        package var candidates: UInt64 = 0
        package var drawn: UInt64 = 0
        package var painted: UInt64 = 0
        package var glyphs: UInt64 = 0
        package var glyphMisses: UInt64 = 0
        package var damagePixels: UInt64 = 0
        package var targetPixels: UInt64 = 0
        package var directTarget = false
        package var passes: UInt64 = 0
        package var backdropRegions: UInt64 = 0
        package var materialReadPixels: UInt64 = 0
        package var planNs: UInt64 = 0
        package var damageNs: UInt64 = 0
        package var accumulatorNs: UInt64 = 0
        package var resolveNs: UInt64 = 0
        package var paintingNs: UInt64 = 0
        package var snapNs: UInt64 = 0
        package var compositeNs: UInt64 = 0
        package var submitNs: UInt64 = 0
        /// Host clock boundaries for the publication, followed by this
        /// attempt's entry into the render core and its output report.
        package var queued: UInt64?
        package var received: UInt64?
        package var rendering: UInt64?
        /// CPU time on the calling render thread between rendering and
        /// submission return. Excludes other threads and descheduled time.
        package var renderThreadNs: UInt64?
        package var reported: UInt64?
        package var acquireNs: UInt64 = 0
        /// Includes the composer, excludes planning and damage.
        package var recordNs: UInt64 = 0
        package var finalizeNs: UInt64 = 0

        package init() {}
    }

    /// Report independently. A drawable can retire before submission returns.
    package enum Event: Sendable {
        case submitted(
            revision: UInt64, target: FrameTarget, end: UInt64, renderer: UInt64?,
            work: Work? = nil)
        /// GPU execution of the final composition submission in host nanoseconds,
        /// when available. Earlier work on independent queues is outside this span.
        case retired(time: UInt64, success: Bool, composition: Range<UInt64>? = nil)
        case presented(Presentation)
        /// The system took the frame and gave no time for it. It can have
        /// shown.
        case untimed
        case discarded, cancelled
    }

    /// These travel by value with the publication. A retry keeps the
    /// original handoff even when the renderer takes a new target.
    package var sceneNs: UInt64 = 0
    package var queued: UInt64?
    package var received: UInt64?
    package let observe: @Sendable (ID, Event) -> Void

    package init(observe: @escaping @Sendable (ID, Event) -> Void) {
        self.observe = observe
    }
}
