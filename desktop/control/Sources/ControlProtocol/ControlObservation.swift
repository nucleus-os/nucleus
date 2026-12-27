package import NucleusPresentation

/// A rectangle in the desktop's logical coordinates.
package struct ControlRect: Codable, Equatable, Sendable {
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// One window as the compositor's model holds it.
package struct ControlWindow: Codable, Equatable, Sendable {
    package var id: UInt64
    package var appId: String
    package var title: String
    /// The client's process; nil for a window whose client the compositor
    /// cannot identify.
    package var processId: Int32?
    /// The systemd unit the client runs in, such as the
    /// `app-nucleus-…@….service` the session launched it as; nil when the
    /// compositor cannot tell. Only the `windows` request reports it.
    package var unit: String?
    /// The window's model frame, chrome included: where it rests, which input
    /// targets, not where a motion in flight shows it.
    package var frame: ControlRect
    package var output: OutputID?
    package var workspace: UInt64?
    package var focused: Bool
    package var minimized: Bool
    package var maximized: Bool
    package var fullscreen: Bool
    /// Whether a motion or an effect of the window is on screen now, or the
    /// window mapped and its opening has yet to start.
    package var animating: Bool
    /// The scale the window's surface is asked to draw at: the largest of
    /// the outputs it is on. Nil for a window without a Wayland surface.
    package var preferredScale: Double?
    /// The scale the client draws at: its buffer's pixels per logical pixel.
    /// Nil before the window shows content.
    package var drawnScale: Double?

    package init(
        id: UInt64, appId: String, title: String, processId: Int32?, frame: ControlRect,
        output: OutputID?, workspace: UInt64?, focused: Bool, minimized: Bool,
        maximized: Bool, fullscreen: Bool, animating: Bool, preferredScale: Double? = nil,
        drawnScale: Double? = nil, unit: String? = nil
    ) {
        self.id = id
        self.appId = appId
        self.title = title
        self.processId = processId
        self.unit = unit
        self.frame = frame
        self.output = output
        self.workspace = workspace
        self.focused = focused
        self.minimized = minimized
        self.maximized = maximized
        self.fullscreen = fullscreen
        self.animating = animating
        self.preferredScale = preferredScale
        self.drawnScale = drawnScale
    }
}

/// The work behind a primary submission. All times use CLOCK_MONOTONIC.
package struct ControlComposition: Codable, Equatable, Sendable {
    package enum Path: String, Codable, Sendable {
        case composed, covered, direct
    }

    /// Only the clock that issued the target can judge it. An observed
    /// image may lack a fixed target, for example after a mode change.
    package enum Outcome: String, Codable, Sendable {
        case onTime, missed, unscored, receipt, virtual
    }

    /// Together with the output, identifies the same submission in a trace.
    package var generation: UInt64
    package var submission: UInt64
    package var path: Path
    package var outcome: Outcome
    /// First redraw request consumed at the tick, absent for a timer alone.
    package var requestedNanoseconds: UInt64?
    /// When the clock selected the target and when work could first start.
    package var armedNanoseconds: UInt64
    package var earliestNanoseconds: UInt64
    /// Cutoff for the immediately preceding refresh if the fixed grid skipped it.
    package var previousCutoffNanoseconds: UInt64?
    /// The presentation the frame aimed at.
    package var targetNanoseconds: UInt64
    /// When composition was due to start: the repaint deadline.
    package var scheduledNanoseconds: UInt64
    /// When composition started.
    package var startNanoseconds: UInt64
    /// When the scene was latched and published, before rendering.
    package var sceneNanoseconds: UInt64?
    /// When the frame was committed to the display.
    package var commitNanoseconds: UInt64?
    /// When the frame was ready to flip, if the display could tell.
    package var readyNanoseconds: UInt64?
    /// GPU pipelines compiled while composing the frame.
    package var compiledPipelines: UInt64

    package init(
        generation: UInt64, submission: UInt64, path: Path, outcome: Outcome,
        requestedNanoseconds: UInt64?, armedNanoseconds: UInt64, earliestNanoseconds: UInt64,
        previousCutoffNanoseconds: UInt64?,
        targetNanoseconds: UInt64, scheduledNanoseconds: UInt64, startNanoseconds: UInt64,
        sceneNanoseconds: UInt64?, commitNanoseconds: UInt64?, readyNanoseconds: UInt64?,
        compiledPipelines: UInt64
    ) {
        self.generation = generation
        self.submission = submission
        self.path = path
        self.outcome = outcome
        self.requestedNanoseconds = requestedNanoseconds
        self.armedNanoseconds = armedNanoseconds
        self.earliestNanoseconds = earliestNanoseconds
        self.previousCutoffNanoseconds = previousCutoffNanoseconds
        self.targetNanoseconds = targetNanoseconds
        self.scheduledNanoseconds = scheduledNanoseconds
        self.startNanoseconds = startNanoseconds
        self.sceneNanoseconds = sceneNanoseconds
        self.commitNanoseconds = commitNanoseconds
        self.readyNanoseconds = readyNanoseconds
        self.compiledPipelines = compiledPipelines
    }
}

/// A submitted frame's planes. The displayed value changes only at flip.
package struct ControlPlane: Codable, Equatable, Sendable {
    /// The primary plane shows a client's buffer.
    package var direct = false
    /// What covers that buffer was composed onto the overlay plane.
    package var overlayPlane = false
    package var reason = "virtual"
    package var transfer = "virtual"
    package var cursorPlane = false
    package var planeConversion = false
    package var linkLimit: Int?
    package var renderNode: String?
    package var displayNode: String?
    package var hdr = false
    package var variableRefresh = false
    package init() {}
}

/// Per-binding counters exclude cursor-only updates from scene totals.
package struct ControlDisplayPath: Codable, Equatable, Sendable {
    package var generation: UInt64
    package var accepted: UInt64 = 0
    package var acceptedDirect: UInt64 = 0
    /// The direct ones that also show the overlay plane.
    package var acceptedCovered: UInt64 = 0
    package var presented: UInt64 = 0
    package var presentedDirect: UInt64 = 0
    /// The direct ones that also show the overlay plane.
    package var presentedCovered: UInt64 = 0
    /// Flips of the cursor plane alone, which the display commits by itself.
    package var cursorPresented: UInt64 = 0
    package var displayed: ControlPlane?
    package var recent: [String] = []

    package init(generation: UInt64) { self.generation = generation }

    package mutating func record(_ reason: String) {
        guard recent.last != reason else { return }
        if recent.count >= 8 { recent.removeFirst() }
        recent.append(reason)
    }
}

/// Where a cursor plane shows the top left corner of its image, in the
/// output's pixels.
package struct ControlCursorPlace: Codable, Equatable, Sendable {
    package var x: Int32
    package var y: Int32

    package init(x: Int32, y: Int32) {
        self.x = x
        self.y = y
    }
}

/// One presentation on one output.
package struct ControlPresentation: Codable, Equatable, Sendable {
    package var output: OutputID
    /// The output's flip counter for this presentation.
    package var sequence: UInt64
    /// Event time on `CLOCK_MONOTONIC`. For a primary with outcome `receipt`
    /// only completion is known. For a cursor move
    /// it is an estimate where the display's driver tells no vblank, which the
    /// frame after it can precede by microseconds.
    package var presentationNanoseconds: UInt64
    /// Primary work, including direct scanout. Absent on cursor-only
    /// updates and on copies without the original clock record.
    package var composition: ControlComposition?
    /// Where the cursor plane shows the cursor from this presentation on; nil
    /// where it shows none, as when the frame holds the cursor.
    package var cursor: ControlCursorPlace?

    package init(output: OutputID, sequence: UInt64, presentationNanoseconds: UInt64) {
        self.output = output
        self.sequence = sequence
        self.presentationNanoseconds = presentationNanoseconds
    }
}

/// An output's presentation record: its latest presentation and how its
/// frames have kept to their deadlines.
package struct ControlOutputFrames: Codable, Equatable, Sendable {
    package var output: OutputID
    package var name: String
    /// The latest presentation; nil before the output's first.
    package var latest: ControlPresentation?
    package var refreshNanoseconds: UInt64
    /// Whether variable refresh timed the latest presentation.
    package var variableRefresh: Bool
    /// Whether the latest presentation scanned a client's buffer out
    /// directly, without composition.
    package var directScanout: Bool
    /// Presentations since the output appeared, cursor-only flips included.
    package var presentedFrames: UInt64
    /// Frames that presented a refresh or more after the one they aimed at.
    package var missedDeadlines: UInt64
    /// Refreshes a frame was composed for that showed nothing new, so the
    /// output presented nothing.
    package var unchangedFrames: UInt64
    /// GPU pipelines compiled while composing the output's frames: each one a
    /// compile a frame waited on.
    package var compiledPipelines: UInt64

    package init(
        output: OutputID, name: String, latest: ControlPresentation?,
        refreshNanoseconds: UInt64, variableRefresh: Bool, directScanout: Bool,
        presentedFrames: UInt64, missedDeadlines: UInt64, unchangedFrames: UInt64,
        compiledPipelines: UInt64
    ) {
        self.output = output
        self.name = name
        self.latest = latest
        self.refreshNanoseconds = refreshNanoseconds
        self.variableRefresh = variableRefresh
        self.directScanout = directScanout
        self.presentedFrames = presentedFrames
        self.missedDeadlines = missedDeadlines
        self.unchangedFrames = unchangedFrames
        self.compiledPipelines = compiledPipelines
    }
}

/// Something that happened in the session, as `watch` streams it.
package struct ControlEvent: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, Equatable, Sendable, CaseIterable {
        case windowMapped = "window-mapped"
        case windowClosed = "window-closed"
        case windowMoved = "window-moved"
        case windowResized = "window-resized"
        case windowFocused = "window-focused"
        case motionStarted = "motion-started"
        case motionSettled = "motion-settled"
        case outputAdded = "output-added"
        case outputPathChanged = "output-path-changed"
        case outputRemoved = "output-removed"
        case framePresented = "frame-presented"
    }

    package var kind: Kind
    /// The window the event concerns, as it stands after it; a closed
    /// window as it last stood.
    package var window: ControlWindow?
    /// The output the event concerns.
    package var output: OutputID?
    /// The presentation that shows the event; nil for one that reached no
    /// screen before the outputs went idle.
    package var presentation: ControlPresentation?

    package init(
        kind: Kind, window: ControlWindow? = nil, output: OutputID? = nil,
        presentation: ControlPresentation? = nil
    ) {
        self.kind = kind
        self.window = window
        self.output = output
        self.presentation = presentation
    }
}

/// What a `watch` request asks for.
package struct ControlWatch: Codable, Equatable, Sendable {
    /// The most `frame-presented` events a second, per output; 0 for none.
    package var framesPerSecond: UInt32

    package init(framesPerSecond: UInt32 = 0) {
        self.framesPerSecond = framesPerSecond
    }
}

/// Where a capture's pixels come from.
package enum ControlCaptureSource: String, Codable, Equatable, Sendable, CaseIterable {
    /// The output's next frame, as screen capture clients see it: the
    /// desktop as it was when the capture was asked for, copied in that
    /// frame's own GPU submission. A frame scanned out directly copies the
    /// client buffer it showed.
    case composited
    /// What the display controller scanned out, from its writeback connector:
    /// planes and the hardware cursor included.
    case writeback
}

/// A `capture` request.
package struct ControlCaptureRequest: Codable, Equatable, Sendable {
    package var output: OutputID
    package var source: ControlCaptureSource

    package init(output: OutputID, source: ControlCaptureSource) {
        self.output = output
        self.source = source
    }
}

/// A captured frame. Its pixels travel beside the response as a sealed
/// memfd of `stride * height` bytes, never inside it.
package struct ControlCapture: Codable, Equatable, Sendable {
    package var output: OutputID
    package var source: ControlCaptureSource
    package var width: UInt32
    package var height: UInt32
    package var stride: UInt32
    /// The pixels' DRM fourcc: `ARGB8888` for composited captures and
    /// `XRGB8888` for writeback. Both lay each pixel out as blue, green, red,
    /// then alpha or padding.
    package var format: String
    /// The presentation that showed the captured frame; nil when its flip's
    /// time was unusable or the output had not presented yet.
    package var presentation: ControlPresentation?
    /// Whether the frame was a client buffer scanned out directly.
    package var directScanout: Bool

    package init(
        output: OutputID, source: ControlCaptureSource, width: UInt32, height: UInt32,
        stride: UInt32, format: String, presentation: ControlPresentation? = nil,
        directScanout: Bool = false
    ) {
        self.presentation = presentation
        self.directScanout = directScanout
        self.output = output
        self.source = source
        self.width = width
        self.height = height
        self.stride = stride
        self.format = format
    }
}
