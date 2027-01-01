internal import CompositorDisplayPlanning
internal import CompositorRenderRuntime
internal import CompositorRendererLinux
package import CompositorServer
internal import CompositorWaylandRuntime
internal import CompositorWindowScene
package import ControlProtocol
import BitmeadowPresentation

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
        var unchangedFrames: UInt64 = 0
        var compiledPipelines: UInt64 = 0
        var path: ControlDisplayPath?
        var pending: [DisplaySubmissionID: ControlPlane] = [:]
        var notified: ControlPlane?
        var previous: ControlPlane?
    }

    private let server: BitmeadowCompositorServer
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

    init(server: BitmeadowCompositorServer, sceneAuthor: WindowSceneAuthor, wayland: WaylandRuntime)
    {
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
                repaintWakes: display.clock.repaintWakes,
                presentedFrames: record.presentedFrames,
                missedDeadlines: display.clock.missedFrames,
                unchangedFrames: record.unchangedFrames,
                compiledPipelines: record.compiledPipelines)
        }
    }

    /// The events ready to send, which the caller now owns.
    package func takeEvents() -> [ControlEvent] {
        noteOutputs()
        // Queries see each flip. Watchers see the settled path after two
        // matching images, or immediately if no further frame is due.
        for display in server.layout.displays {
            guard let record = records[display.id], let plane = record.path?.displayed,
                record.notified != plane, record.previous == plane || display.clock.isIdle
            else { continue }
            records[display.id]?.notified = plane
            ready.append(
                ControlEvent(kind: .outputPathChanged, output: OutputID(rawValue: display.id)))
        }
        if !awaiting.isEmpty,
            server.layout.displays.allSatisfy({
                $0.clock.isIdle && records[$0.id]?.pending.isEmpty != false
            })
        {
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
                x: frame.x, y: frame.y, width: frame.width, height: frame.height),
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

    func path(for id: DisplayID) -> ControlDisplayPath? { records[id]?.path }

    func noteRejection(outputID: DisplayID, generation: UInt64, reply: OutputFrameReply) {
        if records[outputID]?.path?.generation != generation {
            records[outputID] = OutputRecord(path: ControlDisplayPath(generation: generation))
        }
        let decision = reply.decision?.reason ?? "virtual"
        records[outputID]?.path?.record("\(decision):\(reply.result)")
    }

    func noteSubmitted(_ submission: OutputSubmission, decision: ScanoutDecision?, hdr: Bool) {
        let id = submission.outputID
        let generation = submission.outputGeneration
        if records[id]?.path?.generation != generation {
            records[id] = OutputRecord(path: ControlDisplayPath(generation: generation))
        }
        var plane = ControlPlane()
        plane.direct = submission.directScanout
        plane.hdr = hdr
        plane.renderNode = submission.renderNode
        plane.displayNode = submission.displayNode
        if let decision {
            plane.reason = decision.reason
            plane.cursorPlane = decision.cursorPlane
            plane.overlayPlane = decision.overlayPlane
            plane.planeConversion = decision.planeConversion
            plane.linkLimit = decision.linkLimit
            plane.transfer = plane.direct ? "client" : (decision.copy ? "copy" : "shared")
        }
        records[id]?.pending[submission.id] = plane
        records[id]?.path?.accepted &+= 1
        if plane.direct { records[id]?.path?.acceptedDirect &+= 1 }
        if plane.overlayPlane { records[id]?.path?.acceptedCovered &+= 1 }
        records[id]?.path?.record(plane.reason)
        records[id]?.compiledPipelines &+= submission.compiledPipelines
    }

    func notePresented(_ presentation: OutputPresentation, timing: FrameTiming?) {
        let id = presentation.outputID
        guard var record = records[id],
            record.path?.generation == presentation.outputGeneration,
            var plane = record.pending.removeValue(forKey: presentation.id)
        else { return }
        plane.variableRefresh = presentation.variableRefresh
        record.previous = record.path?.displayed
        record.path?.displayed = plane
        record.path?.presented &+= 1
        if plane.direct { record.path?.presentedDirect &+= 1 }
        if plane.overlayPlane { record.path?.presentedCovered &+= 1 }
        var shown = ControlPresentation(
            output: OutputID(rawValue: id), sequence: presentation.sequence,
            presentationNanoseconds: presentation.presentationNs)
        shown.cursor = presentation.cursor.map { ControlCursorPlace(x: $0.x, y: $0.y) }
        if let timing {
            let outcome: ControlComposition.Outcome
            if !presentation.hardwareFlip {
                outcome = .virtual
            } else if presentation.receiptOnly {
                outcome = .receipt
            } else if let missed = timing.missedDeadline {
                outcome = missed ? .missed : .onTime
            } else {
                outcome = .unscored
            }
            shown.composition = ControlComposition(
                generation: presentation.outputGeneration, submission: presentation.submissionID,
                path: plane.overlayPlane ? .covered : (plane.direct ? .direct : .composed),
                outcome: outcome,
                requestedNanoseconds: timing.requestedNs, armedNanoseconds: timing.armedNs,
                earliestNanoseconds: timing.earliestNs,
                targetNanoseconds: timing.targetNs, scheduledNanoseconds: timing.scheduledNs,
                startNanoseconds: timing.latchNs, sceneNanoseconds: timing.sceneNs,
                commitNanoseconds: timing.commitNs, readyNanoseconds: timing.readyNs,
                compiledPipelines: timing.compiledPipelines)
        }
        record.latest = shown
        record.variableRefresh = presentation.variableRefresh
        record.directScanout = plane.direct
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
    func noteCursorPresented(_ presentation: OutputCursorPresentation) {
        let outputID = presentation.outputID
        var shown = ControlPresentation(
            output: OutputID(rawValue: outputID), sequence: presentation.sequence,
            presentationNanoseconds: presentation.presentationNs)
        shown.cursor = presentation.place.map { ControlCursorPlace(x: $0.x, y: $0.y) }
        var record = records[outputID] ?? OutputRecord()
        record.latest = shown
        record.path?.cursorPresented &+= 1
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
        records[outputID]?.unchangedFrames &+= 1
        noteMotion(
            on: outputID, shownBy: subscription == nil ? nil : records[outputID]?.latest)
    }

    func noteDiscarded(_ id: DisplaySubmissionID) {
        guard records[id.outputID]?.pending.removeValue(forKey: id) != nil else { return }
        records[id.outputID]?.path?.record("discarded")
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
