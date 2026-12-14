internal import NucleusCompositorRenderRuntime
package import NucleusCompositorServer
internal import NucleusCompositorWaylandRuntime
internal import NucleusCompositorWindowScene
package import NucleusControlProtocol
import NucleusPresentation

/// What the control socket's `windows`, `frames`, and `watch` read: the
/// desktop's windows, each output's presentation record, and the events that
/// change them, each tagged with the presentation that shows it.
///
/// A model change becomes an event at once but waits for the next
/// presentation on its window's output, or on any output when it has none,
/// so a reader that sees the event can capture the frame showing it. An
/// event no presentation shows is released untagged once every output is
/// idle. Motion starts and settles are read after each presentation, from
/// the scene author.
@MainActor
package final class DesktopObservation: DesktopModelObserver {
    private struct OutputRecord {
        var latest: ControlPresentation?
        var variableRefresh = false
        var directScanout = false
        var presentedFrames: UInt64 = 0
        var compiledPipelines: UInt64 = 0
        /// Whether each submission still awaiting its flip scanned a client
        /// buffer out directly.
        var submittedDirectScanout: [UInt64: Bool] = [:]
    }

    private let server: NucleusCompositorServer
    private let sceneAuthor: WindowSceneAuthor
    private let wayland: WaylandRuntime

    /// What `watch` streams; nil while nobody watches.
    package var subscription: ControlWatch? {
        didSet {
            if subscription == nil {
                awaiting.removeAll()
                ready.removeAll()
            }
        }
    }

    private var records: [DisplayID: OutputRecord] = [:]
    private var windows: [WindowID: ControlWindow] = [:]
    private var animating: Set<WindowID> = []
    private var knownOutputs: Set<DisplayID> = []
    /// Events waiting for the presentation that shows them.
    private var awaiting: [ControlEvent] = []
    /// Events ready to send, oldest first.
    private var ready: [ControlEvent] = []

    init(server: NucleusCompositorServer, sceneAuthor: WindowSceneAuthor, wayland: WaylandRuntime) {
        self.server = server
        self.sceneAuthor = sceneAuthor
        self.wayland = wayland
        server.addObserver(self)
    }

    // MARK: Queries

    /// Every mapped window in the model, back to front: the windows the
    /// event stream reports.
    package var controlWindows: [ControlWindow] {
        server.windows.windows.filter(\.mapped).map { window in
            var description = controlWindow(window)
            description.unit = description.processId.flatMap(Self.unit(ofProcess:))
            return description
        }
    }

    /// The systemd unit `process` runs in: the last component of its cgroup
    /// that names a service or a scope.
    private static func unit(ofProcess process: Int32) -> String? {
        guard
            let membership = try? String(
                contentsOfFile: "/proc/\(process)/cgroup", encoding: .utf8),
            let path = membership.split(separator: "\n").first(where: { $0.hasPrefix("0::") })
        else { return nil }
        return path.dropFirst(3).split(separator: "/").last {
            $0.hasSuffix(".service") || $0.hasSuffix(".scope")
        }.map(String.init)
    }

    /// Each output's presentation record.
    package var controlFrames: [ControlOutputFrames] {
        server.layout.displays.map { display in
            let record = records[display.id] ?? OutputRecord()
            return ControlOutputFrames(
                output: OutputID(rawValue: display.id), name: display.name,
                latest: record.latest, refreshNanoseconds: display.clock.refreshNs,
                variableRefresh: record.variableRefresh, directScanout: record.directScanout,
                presentedFrames: record.presentedFrames,
                missedDeadlines: display.clock.missedFrames,
                compiledPipelines: record.compiledPipelines)
        }
    }

    /// The events ready to send, which the caller now owns.
    package func takeEvents() -> [ControlEvent] {
        noteOutputs()
        if !awaiting.isEmpty, server.layout.displays.allSatisfy({ $0.clock.isIdle }) {
            ready += awaiting
            awaiting.removeAll()
        }
        defer { ready.removeAll() }
        return ready
    }

    // MARK: The model

    package func desktopModelDidChange(_ changes: [DesktopChange]) {
        for change in changes {
            switch change {
            case .windowAdded(let id), .windowChanged(let id):
                windowChanged(id)
            case .windowRemoved(let id):
                guard let last = windows.removeValue(forKey: id) else { continue }
                animating.remove(id)
                queue(ControlEvent(kind: .windowClosed, window: last), on: last.output)
            case .focusChanged(let id):
                for (other, window) in windows where window.focused && other != id {
                    windows[other]?.focused = false
                }
                guard let id, let window = server.windows.window(id: id), window.mapped else {
                    continue
                }
                let current = controlWindow(window)
                windows[id] = current
                queue(ControlEvent(kind: .windowFocused, window: current), on: current.output)
            case .windowSpaceChanged(let id, _):
                windowChanged(id)
            case .spaceAdded, .spaceRemoved, .spaceChanged, .spaceActivated:
                break
            }
        }
    }

    private func windowChanged(_ id: WindowID) {
        guard let window = server.windows.window(id: id) else { return }
        guard window.mapped else {
            if let last = windows.removeValue(forKey: id) {
                animating.remove(id)
                queue(ControlEvent(kind: .windowClosed, window: last), on: last.output)
            }
            return
        }
        let current = controlWindow(window)
        let previous = windows.updateValue(current, forKey: id)
        guard let previous else {
            queue(ControlEvent(kind: .windowMapped, window: current), on: current.output)
            return
        }
        if previous.frame.x != current.frame.x || previous.frame.y != current.frame.y {
            queue(ControlEvent(kind: .windowMoved, window: current), on: current.output)
        }
        if previous.frame.width != current.frame.width
            || previous.frame.height != current.frame.height
        {
            queue(ControlEvent(kind: .windowResized, window: current), on: current.output)
        }
    }

    private func controlWindow(_ window: Window) -> ControlWindow {
        let frame = window.frame
        let surface = window.surfaceObjectId
        let scales = surface == 0 ? nil : wayland.scales(surfaceObjectId: surface)
        return ControlWindow(
            id: window.id, appId: window.appId, title: window.title,
            processId: surface == 0 ? nil : wayland.clientProcessID(surfaceObjectId: surface),
            frame: ControlRect(
                x: frame.x, y: frame.y, width: Double(frame.width), height: Double(frame.height)),
            output: window.currentOutputID.map { OutputID(rawValue: $0) },
            workspace: server.spaces.assignedSpace(forWindow: window.id).map { UInt64($0) },
            focused: server.windows.focusedWindow?.id == window.id,
            minimized: window.minimized, maximized: window.activeMaximized,
            fullscreen: window.activeFullscreen,
            animating: surface != 0
                && (wayland.isOpening(window.id)
                    || sceneAuthor.isAnimating(surfaceID: UInt64(surface))),
            preferredScale: scales?.preferred,
            drawnScale: scales?.drawn)
    }

    private func queue(_ event: ControlEvent, on output: OutputID?) {
        guard subscription != nil else { return }
        var event = event
        event.output = output
        awaiting.append(event)
    }

    // MARK: Presentations

    func noteSubmitted(
        outputID: UInt64, submissionID: UInt64, directScanout: Bool, compiledPipelines: UInt64
    ) {
        records[outputID, default: OutputRecord()].submittedDirectScanout[submissionID] =
            directScanout
        records[outputID, default: OutputRecord()].compiledPipelines &+= compiledPipelines
    }

    func notePresented(_ presentation: OutputPresentation, timing: FrameTiming?) {
        let id = presentation.outputID
        var record = records[id] ?? OutputRecord()
        var shown = ControlPresentation(
            output: OutputID(rawValue: id), sequence: presentation.sequence,
            presentationNanoseconds: presentation.presentationNs)
        if let timing, timing.presentationNs == presentation.presentationNs {
            shown.composition = ControlComposition(
                requestedNanoseconds: timing.requestedNs, armedNanoseconds: timing.armedNs,
                earliestNanoseconds: timing.earliestNs,
                previousCutoffNanoseconds: timing.previousCutoffNs,
                targetNanoseconds: timing.targetNs, scheduledNanoseconds: timing.scheduledNs,
                startNanoseconds: timing.latchNs, sceneNanoseconds: timing.sceneNs,
                commitNanoseconds: timing.commitNs, readyNanoseconds: timing.readyNs,
                compiledPipelines: timing.compiledPipelines)
        }
        record.latest = shown
        record.variableRefresh = presentation.variableRefresh
        record.directScanout =
            record.submittedDirectScanout.removeValue(forKey: presentation.submissionID) ?? false
        record.submittedDirectScanout = record.submittedDirectScanout.filter {
            $0.key > presentation.submissionID
        }
        record.presentedFrames &+= 1
        records[id] = record
        guard subscription != nil else {
            noteMotion(on: id, shownBy: nil)
            return
        }
        noteOutputs()
        noteMotion(on: id, shownBy: shown)
        let output = OutputID(rawValue: id)
        var waiting: [ControlEvent] = []
        for var event in awaiting {
            if event.output == nil || event.output == output {
                event.presentation = shown
                ready.append(event)
            } else {
                waiting.append(event)
            }
        }
        awaiting = waiting
        if subscription?.framesPerSecond ?? 0 > 0 {
            ready.append(
                ControlEvent(kind: .framePresented, output: output, presentation: shown))
        }
    }

    /// `outputID` flipped a commit of its cursor plane alone: a presentation
    /// with no composed frame of its own, which shows no window event.
    func noteCursorPresented(outputID: UInt64, sequence: UInt64, presentationNs: UInt64) {
        let shown = ControlPresentation(
            output: OutputID(rawValue: outputID), sequence: sequence,
            presentationNanoseconds: presentationNs)
        var record = records[outputID] ?? OutputRecord()
        record.latest = shown
        record.presentedFrames &+= 1
        records[outputID] = record
        guard subscription != nil else { return }
        noteOutputs()
        if subscription?.framesPerSecond ?? 0 > 0 {
            ready.append(
                ControlEvent(
                    kind: .framePresented, output: OutputID(rawValue: outputID),
                    presentation: shown))
        }
    }

    /// `outputID` composed a frame with nothing new to show, so it still
    /// shows its latest presentation: a motion that ended in that frame
    /// settled on it. A spring's last step can change nothing on screen, as
    /// at a high or variable refresh, and then no flip follows to report it.
    func noteUnchanged(outputID: UInt64) {
        noteMotion(
            on: outputID, shownBy: subscription == nil ? nil : records[outputID]?.latest)
    }

    func noteDiscarded(outputID: UInt64, submissionID: UInt64) {
        records[outputID]?.submittedDirectScanout[submissionID] = nil
    }

    /// Windows on `outputID` whose motion started or settled with the
    /// presentation `shown`.
    private func noteMotion(on outputID: UInt64, shownBy shown: ControlPresentation?) {
        for window in server.windows.windows where window.mapped && window.surfaceObjectId != 0 {
            guard window.currentOutputID == outputID || window.currentOutputID == nil else {
                continue
            }
            let moving = sceneAuthor.isAnimating(surfaceID: UInt64(window.surfaceObjectId))
            guard moving != animating.contains(window.id) else { continue }
            if moving { animating.insert(window.id) } else { animating.remove(window.id) }
            let current = controlWindow(window)
            windows[window.id] = current
            if let shown {
                ready.append(
                    ControlEvent(
                        kind: moving ? .motionStarted : .motionSettled, window: current,
                        output: current.output, presentation: shown))
            }
        }
    }

    /// Outputs that appeared or went since the last look.
    private func noteOutputs() {
        let current = Set(server.layout.displays.map(\.id))
        guard current != knownOutputs else { return }
        if subscription != nil {
            for id in current.subtracting(knownOutputs).sorted() {
                ready.append(ControlEvent(kind: .outputAdded, output: OutputID(rawValue: id)))
            }
            for id in knownOutputs.subtracting(current).sorted() {
                ready.append(ControlEvent(kind: .outputRemoved, output: OutputID(rawValue: id)))
            }
        }
        for id in knownOutputs.subtracting(current) { records[id] = nil }
        knownOutputs = current
    }
}
