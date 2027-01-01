import BitmeadowGraphics
internal import CompositorRenderRuntime  // private framework implementation
package import CompositorColorProfile
import BitmeadowDiagnostics
import Renderer
package import CompositorRendererLinux
package import CompositorServer
package import CompositorWaylandRuntime
internal import CompositorWindowManager
package import BitmeadowConfig

/// The sole owner of the session's outputs.
///
/// Each connected output is one record: the hardware the backend reports and
/// the `OutputState` applied to it. One reconcile applies every change, in one
/// order, to the backend, the layout's `Display`, and the Wayland
/// advertisements, and republishes every connected output, enabled or not,
/// as an output-management head. A mode or pipeline change is a modeset;
/// placement, scale, and variable refresh change in place. Nothing else writes
/// an output's representation.
@MainActor
package final class OutputTopology {
    /// One connected output.
    private struct Record {
        var hardware: ConnectedOutput
        /// The state applied, or, while the output is disabled or failed to
        /// attach, the state it would take when enabled.
        var state: OutputState
        /// What the backend drives the output with; nil while it is not
        /// attached.
        var attachment: OutputAttachment?
        /// Why the last attach failed, until one succeeds.
        var attachFailure: OutputAttachFailure?
        /// Where the output sits when nothing places it: beside the desktop
        /// as it stood when the output first joined. Fixed from then on, so
        /// other outputs coming and going never move it.
        var home: (x: Double, y: Double)?

        var isShown: Bool { attachment != nil }
    }

    /// What a reconcile wants for one connected output.
    private struct Desired {
        var enabled: Bool
        /// The timing the output runs at.
        var mode: OutputModeChoice
        var scale: Double
        /// Nil places the output automatically when it joins the desktop.
        var position: (x: Double, y: Double)?
        /// Nil keeps the backend's default.
        var adaptiveSync: Bool?
        /// The ICC profile the configuration file names; nil characterizes
        /// the output from its EDID.
        var colorProfile: String?
        /// SDR white, in cd/m², when the configuration asks for HDR10; nil
        /// runs the output in SDR.
        var hdrSDRWhite: Double?
    }

    private var records: [DisplayID: Record] = [:]
    /// The binding that drives each shown output, as the backend last
    /// confirmed it. Every frame request names one.
    private(set) var bindings: [DisplayID: UInt64] = [:]
    /// The home of an output that left, so a replug returns it there.
    private var rememberedHomes: [DisplayID: (x: Double, y: Double)] = [:]
    private let defaultScale: Double
    /// Changes applied through wlr-output-management, keyed by output. They
    /// outrank the configuration file within a session, and adopting a
    /// configuration clears them: persistence is the client's job, which is
    /// why kanshi re-applies on hotplug.
    private var protocolOverrides: [DisplayID: OutputConfig] = [:]
    /// The configuration file's entries, matched by display or connector.
    private var configuredOutputs: [OutputConfig] = []
    /// Newer entries, which the next reconcile takes: a display tool's edit
    /// still being applied must not outlive them.
    private var adoptedConfiguration: [OutputConfig]?
    /// Why each output cannot run the mode it is asked for, reported once
    /// per configuration.
    private var modeFailures: [DisplayID: OutputModeFailure] = [:]
    /// Each ICC profile the configuration names, parsed once per
    /// configuration.
    /// Why an output the configuration runs in HDR10 runs in SDR, until the
    /// configuration changes.
    private var hdrFailures: [DisplayID: String] = [:]
    private var colorProfiles: [String: Result<ColorProfileCharacterization, ColorProfileError>] =
        [:]
    private let server: BitmeadowCompositorServer
    private let windowManager: WindowManager
    private let backend: any OutputBackend
    private let frameDemand: DisplayFrameDemand
    private let waylandRuntime: WaylandRuntime

    /// Whether a change is being applied. Each is worked out from what the
    /// one before it left, so the rest wait in `turns`, in order.
    private var isChanging = false
    private var turns: [CheckedContinuation<Void, Never>] = []
    /// The outputs the change being applied retires or attaches. They take no
    /// frame until it ends.
    private(set) var changing: Set<DisplayID> = []
    /// Resumes a change that waits for a display to let go of its last frame.
    private var drained: CheckedContinuation<Void, Never>?
    /// Counts the calls to `retryDraining`, so a change that began before one
    /// doesn't wait for another.
    private var drainEvents: UInt64 = 0
    /// The last reconcile asked for, the last one a pass has covered, and
    /// whether that pass applied.
    private var requestedReconcile: UInt64 = 0
    private var coveredReconcile: UInt64 = 0
    private var reconciled = false
    /// Names a display tool's edit. A newer change supersedes it.
    private var currentEdit: UInt64 = 0
    /// Counts the calls to `cancelChanges`: a change asked for before the
    /// last one stops at its next step.
    private var cancellations: UInt64 = 0
    /// A change ended, perhaps long after whatever asked for it: the outputs
    /// it held back can take frames.
    package var onChangeEnded: (() -> Void)?
    /// Whether the seat's lid is closed, which the next reconcile applies.
    package var lidClosed = false

    init(
        defaultScale: Double,
        server: BitmeadowCompositorServer,
        windowManager: WindowManager,
        backend: any OutputBackend,
        frameDemand: DisplayFrameDemand,
        waylandRuntime: WaylandRuntime
    ) {
        self.defaultScale = max(0.01, defaultScale)
        self.server = server
        self.windowManager = windowManager
        self.backend = backend
        self.frameDemand = frameDemand
        self.waylandRuntime = waylandRuntime
    }

    /// Every connected output's current state, enabled or not.
    func requestedFeatures(_ id: DisplayID) -> (hdr: Bool, vrr: Bool?) {
        guard let output = records[id]?.hardware else { return (false, nil) }
        let configured = configuredOutputs.entry(
            connector: output.name, make: output.make, model: output.model, serial: output.serial)
        return (configured?.hdr == true, (protocolOverrides[id] ?? configured)?.adaptiveSync)
    }

    package var states: [OutputState] {
        records.values.map(\.state).sorted { $0.id < $1.id }
    }

    /// Why the output with `id` last failed to attach, if it did.
    package func attachFailure(of id: DisplayID) -> OutputAttachFailure? {
        records[id]?.attachFailure
    }

    // MARK: Inputs

    /// Adopt the configuration file's output entries, replacing every change
    /// a display tool applied, and apply them.
    @discardableResult
    package func adoptConfiguration(_ outputs: [OutputConfig]) async -> Bool {
        adoptedConfiguration = outputs
        return await reconcile()
    }

    /// Take the entries adopted last, before anything is worked out from them.
    private func takeConfiguration() {
        guard let outputs = adoptedConfiguration else { return }
        adoptedConfiguration = nil
        configuredOutputs = outputs
        colorProfiles.removeAll()
        hdrFailures.removeAll()
        modeFailures.removeAll()
        protocolOverrides.removeAll()
    }

    /// Why an output-management configuration cannot apply, or nil.
    package func rejection(
        _ requests: [OutputConfigurationRequest]
    ) -> OutputConfigurationRejection? {
        var enabled = Set(records.values.filter(\.state.enabled).map(\.state.id))
        for request in requests {
            guard let record = records[request.outputID] else { return .unknownHead }
            if let mode = request.mode,
                case .failure = Self.modeChoice(
                    mode, on: record.hardware, current: record.attachment?.mode)
            {
                return .modeUnavailable
            }
            if request.enabled {
                enabled.insert(request.outputID)
            } else {
                enabled.remove(request.outputID)
            }
        }
        if enabled.isEmpty && !records.isEmpty { return .lastEnabledOutput }
        func isPanel(_ id: DisplayID) -> Bool {
            records[id].map { Self.isInternalPanel($0.hardware) } ?? false
        }
        if lidClosed, enabled.contains(where: { !isPanel($0) }),
            requests.contains(where: {
                $0.enabled && isPanel($0.outputID) && records[$0.outputID]?.state.enabled == false
            })
        {
            return .lidClosed
        }
        return nil
    }

    // MARK: One change at a time

    private func takeTurn() async {
        guard isChanging else {
            isChanging = true
            return
        }
        await withCheckedContinuation { turns.append($0) }
    }

    private func endTurn() {
        changing.removeAll()
        if turns.isEmpty { isChanging = false } else { turns.removeFirst().resume() }
        onChangeEnded?()
    }

    /// Wait until a display may have let go of its last frame since the
    /// `seen`th call to `retryDraining`.
    private func drain(since seen: UInt64) async {
        guard drainEvents == seen else { return }
        await withCheckedContinuation { drained = $0 }
    }

    /// A display flipped. A change that waits for one of their last frames
    /// looks again.
    package func retryDraining() {
        drainEvents &+= 1
        drained.take()?.resume()
    }

    private func supersedeEdit() {
        currentEdit &+= 1
        retryDraining()
    }

    /// Stop every change where it stands: the session pauses or ends, which
    /// retires every output. The next reconcile attaches them again.
    package func cancelChanges() {
        cancellations &+= 1
        retryDraining()
    }

    /// Wait until every change asked for before now ended.
    package func changesEnded() async {
        await takeTurn()
        endTurn()
    }

    // MARK: Display tools

    /// Apply what a display tool asks for, all of it or none. `testing` only
    /// answers whether it could. An edit waits its turn and for its outputs'
    /// last frames. It is cancelled once a newer change supersedes it or
    /// `isLive` says nobody waits for it.
    package func apply(
        _ requests: [OutputConfigurationRequest], testing: Bool = false,
        isLive: @MainActor () -> Bool = { true }
    ) async -> OutputConfigurationResult {
        if !testing { supersedeEdit() }
        let edit = currentEdit
        let started = cancellations
        await takeTurn()
        defer { endTurn() }
        while true {
            guard isLive(), testing || currentEdit == edit, cancellations == started else {
                return .cancelled
            }
            let seen = drainEvents
            switch await attempt(requests, testing: testing) {
            case nil:
                await drain(since: seen)
            case .failed where cancellations != started:
                return .cancelled
            case .failed where !testing:
                // A change across display devices commits on one after the
                // other, so a later device's failure leaves an earlier one's
                // new outputs stale. They take the applied state again.
                await applyConnectedOutputs(asOf: started)
                return .failed
            case .cancelled where !testing:
                // The edit was made against outputs that are gone.
                await applyConnectedOutputs(asOf: started)
                return .cancelled
            case let result?:
                return result
            }
        }
    }

    /// One attempt at an edit, from the outputs as they are now. Nil when a
    /// display still shows a frame the edit has to wait for.
    ///
    /// An edit is made against a snapshot. Only success may replace the
    /// applied overrides and publish layout changes.
    private func attempt(
        _ requests: [OutputConfigurationRequest], testing: Bool
    ) async -> OutputConfigurationResult? {
        guard rejection(requests) == nil,
            Set(requests.map(\.outputID)).count == requests.count,
            let proposal = await backend.proposeTopology()
        else { return .failed }
        // Discovery assigns a new serial on every scan. Compare all
        // connector facts and routing against the published inventory.
        guard proposal.outputs.count == records.count,
            proposal.outputs.allSatisfy({ output in
                guard let record = records[output.id] else { return false }
                var expected = record.hardware
                expected.topologyGeneration = proposal.generation
                expected.driven = record.isShown
                return output == expected
            })
        else { return .cancelled }

        var overrides = protocolOverrides
        var candidates = records
        var changes = OutputDeviceChanges(generation: proposal.generation)
        let byID = Dictionary(uniqueKeysWithValues: requests.map { ($0.outputID, $0) })
        for output in proposal.outputs {
            let id = output.id
            guard let request = byID[id], var record = records[id] else { continue }
            let configured = configuredOutputs.entry(
                connector: output.name, make: output.make,
                model: output.model, serial: output.serial)
            let prior = overrides[id]
            let position =
                request.positionX.flatMap { x in
                    request.positionY.map { y in OutputPosition(x: Double(x), y: Double(y)) }
                } ?? prior?.position ?? configured?.position
            let edit = OutputConfig(
                name: output.name, enabled: request.enabled,
                mode: request.mode ?? prior?.mode ?? configured?.mode,
                scale: request.scale ?? prior?.scale ?? configured?.scale, position: position,
                adaptiveSync: request.adaptiveSync ?? prior?.adaptiveSync
                    ?? configured?.adaptiveSync)
            overrides[id] = edit
            record.hardware = output
            record.state.enabled = request.enabled
            if !request.enabled {
                if record.isShown { changes.disable.insert(id) }
                record.attachment = nil
                record.state.adaptiveSync = false
            } else {
                guard
                    case .success(let choice) = Self.modeChoice(
                        edit.mode, on: output,
                        current: record.attachment?.mode)
                else { return .failed }
                record.state.mode = DisplayMode(choice.mode)
                if case .custom = choice {
                    record.state.customMode = true
                } else {
                    record.state.customMode = false
                }
                record.state.fractionalScale = OutputState.quantizedScale(
                    edit.scale ?? defaultScale)
                if let position {
                    record.state.logicalX = position.x
                    record.state.logicalY = position.y
                }
                if record.home == nil {
                    record.home = (record.state.logicalX, record.state.logicalY)
                }
                let attachment = Self.attachment(
                    for: record.state, mode: choice, adaptiveSync: edit.adaptiveSync)
                if record.attachment?.mode != choice {
                    changes.replace.append(.init(output, attachment))
                } else if record.attachment != attachment {
                    changes.adjust.append(.init(output, attachment))
                }
                record.attachment = attachment
                record.attachFailure = nil
            }
            candidates[id] = record
        }

        if !testing { changing = changes.retiring }
        switch await backend.configure(changes, testing: testing) {
        case .failed: return .failed
        case .draining: return testing ? .failed : nil
        case .complete: break
        }
        if testing { return .succeeded }
        let previous = records
        let shown = Set(candidates.values.filter(\.isShown).map(\.state.id))
        let generations = await backend.commit(
            generation: proposal.generation, appliedOutputIDs: shown)
        for id in shown {
            candidates[id]?.state.adaptiveSync = backend.adaptiveSyncEnabled(outputID: id)
        }
        records = candidates
        protocolOverrides = overrides
        // Install destinations before migrating a window off a head
        // disabled in the same request.
        for state in states where state.enabled && previous[state.id]?.state != state {
            show(state)
        }
        for id in changes.disable.sorted() { withdraw(id) }
        adoptBindings(generations)
        refreshDerivedOutputState()
        waylandRuntime.publishOutputHeads(states)
        return .succeeded
    }

    // MARK: Reconciling

    /// Bring every output to what is connected and configured. Returns
    /// whether it was, once it is. A burst of calls while another change is
    /// applied takes one pass.
    @discardableResult
    package func reconcile() async -> Bool {
        supersedeEdit()
        requestedReconcile &+= 1
        let request = requestedReconcile
        let started = cancellations
        await takeTurn()
        defer { endTurn() }
        guard cancellations == started else { return false }
        if coveredReconcile < request { await applyConnectedOutputs(asOf: started) }
        return reconciled
    }

    /// Apply the connected outputs, unless a call to `cancelChanges` follows
    /// the `started`th. `reconciled` says whether it did.
    private func applyConnectedOutputs(asOf started: UInt64) async {
        reconciled = false
        while cancellations == started {
            // Each pass looks at the outputs anew, so it covers everything
            // asked for before it.
            coveredReconcile = requestedReconcile
            takeConfiguration()
            let seen = drainEvents
            if let result = await attemptConnectedOutputs(asOf: started) {
                reconciled = result
                return
            }
            await drain(since: seen)
        }
    }

    /// One pass over the outputs connected now. Nil when a display still
    /// shows a frame the pass has to wait for, with nothing changed.
    private func attemptConnectedOutputs(asOf started: UInt64) async -> Bool? {
        guard let proposal = await backend.proposeTopology() else {
            logRuntime("output topology: discovery failed; preserving applied outputs")
            return false
        }
        let connected = Dictionary(uniqueKeysWithValues: proposal.outputs.map { ($0.id, $0) })
        let desired = desiredStates(for: proposal.outputs)

        // Classify every output against what is shown.
        let removed = records.keys.filter { connected[$0] == nil }.sorted()
        var modeset: [DisplayID] = []
        var reconfigured: [DisplayID] = []
        var hidden: [DisplayID] = []
        for output in proposal.outputs {
            let want = desired[output.id]!
            guard let record = records[output.id] else {
                if want.enabled { modeset.append(output.id) }
                continue
            }
            switch (record.isShown, want.enabled) {
            case (true, false):
                hidden.append(output.id)
            case (false, true):
                modeset.append(output.id)
            case (true, true):
                // HDR10 changes what the connector signals, which only a
                // modeset applies.
                if !output.driven || Self.pipelineChanged(record.hardware, output)
                    || record.attachment?.mode != want.mode
                    || record.attachment?.color.hdr
                        != resolvedState(output, want, previous: record.state).color.hdr
                {
                    modeset.append(output.id)
                } else if Self.attachment(
                    for: resolvedState(output, want, previous: record.state), want)
                    != record.attachment
                {
                    reconfigured.append(output.id)
                }
            case (false, false):
                break
            }
        }

        // Retire every shown output that leaves, hides, or modesets, all or
        // none, before anything else changes.
        let retiring = Set(
            (removed + hidden + modeset).filter { records[$0]?.isShown == true })
        changing = retiring.union(modeset)
        let retired = await backend.retire(retiring)
        // A pause or a shutdown retires every output.
        guard cancellations == started else { return false }
        switch retired {
        case .draining:
            logRuntime("output topology: waiting for kernel presentation state to retire")
            return nil
        case .failed:
            logRuntime("output topology: atomic retirement failed; preserving applied outputs")
            return false
        case .complete:
            break
        }

        for id in removed {
            if let home = records.removeValue(forKey: id)?.home {
                rememberedHomes[id] = home
            }
            withdraw(id)
        }
        for id in hidden {
            records[id]?.attachment = nil
            records[id]?.state.enabled = false
            withdraw(id)
        }
        for output in proposal.outputs {
            let want = desired[output.id]!
            if modeset.contains(output.id) {
                guard await attach(output, want, asOf: started) else { return false }
            } else if reconfigured.contains(output.id), var record = records[output.id] {
                let state = resolvedState(output, want, previous: record.state)
                let attachment = Self.attachment(for: state, want)
                if backend.reconfigure(output.id, attachment) {
                    record.attachment = attachment
                    record.state = state
                    record.state.adaptiveSync = backend.adaptiveSyncEnabled(outputID: output.id)
                    record.hardware = output
                    records[output.id] = record
                    show(record.state)
                } else {
                    // The backend lost the output under us: attach it anew.
                    changing.insert(output.id)
                    _ = await backend.retire([output.id])
                    guard cancellations == started else { return false }
                    records[output.id]?.attachment = nil
                    guard await attach(output, want, asOf: started) else { return false }
                }
            } else {
                // Shown and unchanged, or not shown: keep the facts current.
                var record =
                    records[output.id]
                    ?? Record(
                        hardware: output,
                        state: resolvedState(output, want, previous: nil),
                        attachment: nil, attachFailure: nil)
                record.hardware = output
                let state = resolvedState(output, want, previous: record.state)
                if record.isShown {
                    if state != record.state {
                        record.state = state
                        show(state)
                    }
                } else {
                    record.state = state
                    record.state.enabled = false
                }
                records[output.id] = record
            }
        }

        let generations = await backend.commit(
            generation: proposal.generation,
            appliedOutputIDs: Set(records.values.filter(\.isShown).map(\.state.id)))
        adoptBindings(generations)
        refreshDerivedOutputState()
        // Every reconcile ends by republishing the heads, so a display tool
        // cannot be left reasoning about outputs that changed, and its
        // outstanding configurations are cancelled rather than applied
        // against stale state.
        waylandRuntime.publishOutputHeads(states)
        return true
    }

    // MARK: Steps

    /// What each connected output should be: a display tool's change, else
    /// the configuration file, else the session defaults and the output's
    /// home. A closed lid turns the internal panels off while another output
    /// shows, which outranks a display tool, since nothing on a closed panel
    /// can be seen; with no other output, the lid is logind's to act on. The
    /// last enabled output stays enabled.
    private func desiredStates(for outputs: [ConnectedOutput]) -> [DisplayID: Desired] {
        var desired: [DisplayID: Desired] = [:]
        for output in outputs {
            let configured = configuredOutputs.entry(
                connector: output.name, make: output.make, model: output.model,
                serial: output.serial)
            let entry = protocolOverrides[output.id] ?? configured
            desired[output.id] = Desired(
                enabled: entry?.enabled ?? true,
                mode: mode(for: output, requested: entry?.mode),
                scale: entry?.scale ?? defaultScale,
                position: entry?.position.map { ($0.x, $0.y) }
                    ?? records[output.id]?.home
                    ?? rememberedHomes[output.id],
                adaptiveSync: entry?.adaptiveSync,
                // Display tools set placement, never color.
                colorProfile: configured?.colorProfile,
                hdrSDRWhite: configured?.hdr == true
                    ? configured?.sdrWhite ?? OutputConfig.defaultSDRWhite : nil)
        }
        let panels = outputs.filter(Self.isInternalPanel)
        if lidClosed, !panels.isEmpty,
            outputs.contains(where: { !Self.isInternalPanel($0) && desired[$0.id]!.enabled })
        {
            for panel in panels { desired[panel.id]?.enabled = false }
            if panels.contains(where: { records[$0.id]?.isShown == true }) {
                logRuntime("output topology: the lid closed; turning the internal panels off")
            }
        }
        if !outputs.isEmpty, !desired.values.contains(where: \.enabled) {
            let kept =
                records.values.first(where: \.state.enabled)?.state.id
                ?? outputs.map(\.id).min()!
            desired[kept]?.enabled = true
            logRuntime("output topology: keeping output \(kept) enabled; it is the last one")
        }
        return desired
    }

    /// Whether `output` is a laptop's built-in panel, which its lid covers:
    /// an eDP, LVDS or DSI connector.
    static func isInternalPanel(_ output: ConnectedOutput) -> Bool {
        ["eDP-", "LVDS-", "DSI-"].contains { output.name.hasPrefix($0) }
    }

    /// The timing `output` runs at when asked for `requested`: its preferred
    /// one when nothing is asked for or what is asked for cannot run, which
    /// is reported once per configuration.
    private func mode(for output: ConnectedOutput, requested: OutputMode?) -> OutputModeChoice {
        switch Self.modeChoice(requested, on: output, current: records[output.id]?.attachment?.mode)
        {
        case .success(let choice):
            modeFailures[output.id] = nil
            return choice
        case .failure(let failure):
            if modeFailures[output.id] != failure {
                modeFailures[output.id] = failure
                BitmeadowLogger(subsystem: "configuration").error(
                    "output \(output.name): \(failure); it runs at \(output.preferredMode)")
            }
            return .listed(output.preferredMode)
        }
    }

    /// Why the output with `id` does not run the mode it is asked for, if it
    /// does not.
    package func modeFailure(of id: DisplayID) -> OutputModeFailure? {
        modeFailures[id]
    }

    /// The timing `requested` names on `output`. With no refresh, the
    /// highest listed at that size; with one, the listed refresh nearest it
    /// within 1 Hz. A size or refresh not listed is generated with VESA CVT
    /// when the request is custom, at 60 Hz if it names no refresh, unless
    /// the custom timing `current` already runs matches it.
    package static func modeChoice(
        _ requested: OutputMode?, on output: ConnectedOutput, current: OutputModeChoice? = nil
    ) -> Result<OutputModeChoice, OutputModeFailure> {
        guard let requested else { return .success(.listed(output.preferredMode)) }
        let sized = output.modes.filter {
            $0.pixelWidth == requested.width && $0.pixelHeight == requested.height
        }
        if let refresh = requested.refresh {
            let wanted = refresh * 1_000
            if let nearest = sized.min(by: {
                abs(Double($0.refreshMhz) - wanted) < abs(Double($1.refreshMhz) - wanted)
            }), abs(Double(nearest.refreshMhz) - wanted) <= 1_000 {
                return .success(.listed(nearest))
            }
        } else if let fastest = sized.max(by: { $0.refreshMhz < $1.refreshMhz }) {
            return .success(.listed(fastest))
        }
        guard requested.custom == true else {
            return .failure(.notListed(requested, listed: output.modes))
        }
        if case .custom(let running)? = current,
            running.mode.pixelWidth == requested.width,
            running.mode.pixelHeight == requested.height,
            abs(Double(running.refreshMhz) - (requested.refresh ?? 60) * 1_000) <= 1_000
        {
            return .success(.custom(running))
        }
        guard
            let timing = CVTTiming(
                width: requested.width, height: requested.height,
                refreshHz: requested.refresh ?? 60)
        else { return .failure(.noTiming(requested)) }
        return .success(.custom(timing))
    }

    /// The state `output` takes under `want`. An output without a position
    /// joins the desktop to the right of what is shown.
    private func resolvedState(
        _ output: ConnectedOutput, _ want: Desired, previous: OutputState?
    ) -> OutputState {
        let position = want.position ?? server.layout.automaticPlacement()
        return OutputState(
            id: output.id,
            name: output.name,
            make: output.make,
            model: output.model,
            serial: output.serial,
            mode: DisplayMode(want.mode.mode),
            customMode: { if case .custom = want.mode { true } else { false } }(),
            preferredMode: DisplayMode(output.preferredMode),
            modes: output.modes.map(DisplayMode.init),
            physicalWidthMM: output.physicalWidthMM,
            physicalHeightMM: output.physicalHeightMM,
            color: colorState(output, want),
            logicalX: position.x,
            logicalY: position.y,
            fractionalScale: want.scale,
            adaptiveSyncCapable: output.adaptiveSyncCapable,
            adaptiveSync: previous?.adaptiveSync ?? false,
            enabled: want.enabled)
    }

    /// How `output` shows color: in HDR10 when the configuration asks and
    /// the output can, else characterized by the configuration's ICC
    /// profile, else by its EDID. A profile that cannot characterize it, and
    /// HDR10 an output cannot run, are configuration errors, reported once
    /// per configuration.
    private func colorState(_ output: ConnectedOutput, _ want: Desired) -> OutputColorState {
        if let sdrWhite = want.hdrSDRWhite, hdrFailures[output.id] == nil {
            if let hdr = OutputColorState(hdrFacts: output.colorFacts, sdrWhite: sdrWhite) {
                return hdr
            }
            noteHDRFailure(
                output, "the display's EDID or its connector does not support HDR10")
        }
        return sdrColorState(output, profile: want.colorProfile)
    }

    private func noteHDRFailure(_ output: ConnectedOutput, _ reason: String) {
        hdrFailures[output.id] = reason
        BitmeadowLogger(subsystem: "configuration").error(
            "output \(output.name): \(reason); it runs in SDR")
    }

    /// Why the configuration's HDR10 for `id` does not apply, if it asks
    /// for HDR10 and it does not.
    package func hdrFailure(of id: DisplayID) -> String? {
        hdrFailures[id]
    }

    private func sdrColorState(_ output: ConnectedOutput, profile path: String?) -> OutputColorState
    {
        guard let path else { return OutputColorState(facts: output.colorFacts, profile: nil) }
        let parsed: Result<ColorProfileCharacterization, ColorProfileError>
        if let cached = colorProfiles[path] {
            parsed = cached
        } else {
            parsed = Result { () throws(ColorProfileError) in
                try ColorProfile.characterize(contentsOf: path)
            }
            colorProfiles[path] = parsed
            if case .failure(let error) = parsed {
                BitmeadowLogger(subsystem: "configuration").error(
                    "output \(output.name): \(error); its colors follow its EDID")
            }
        }
        switch parsed {
        case .success(let characterization):
            return OutputColorState(facts: output.colorFacts, profile: (path, characterization))
        case .failure:
            return OutputColorState(facts: output.colorFacts, profile: nil)
        }
    }

    /// Why the configuration's ICC profile for `id` does not characterize
    /// it, if it names one that fails.
    package func colorProfileFailure(of id: DisplayID) -> ColorProfileError? {
        guard let record = records[id],
            let path = configuredOutputs.entry(
                connector: record.hardware.name, make: record.hardware.make,
                model: record.hardware.model, serial: record.hardware.serial)?.colorProfile,
            case .failure(let error) = colorProfiles[path]
        else { return nil }
        return error
    }

    /// What the backend drives `state` with.
    private static func attachment(for state: OutputState, _ want: Desired) -> OutputAttachment {
        attachment(for: state, mode: want.mode, adaptiveSync: want.adaptiveSync)
    }

    private static func attachment(
        for state: OutputState, mode: OutputModeChoice,
        adaptiveSync: Bool?
    ) -> OutputAttachment {
        let rect = state.logicalRect
        return OutputAttachment(
            mode: mode,
            logicalX: rect.x, logicalY: rect.y,
            logicalWidth: rect.width, logicalHeight: rect.height,
            fractionalScale: state.fractionalScale, adaptiveSync: adaptiveSync,
            color: state.color)
    }

    /// Attach `output` with a modeset and show it, or record why it failed and
    /// withdraw whatever showed it. Returns false, with nothing recorded, when
    /// changes were cancelled meanwhile: the backend retires every output
    /// then, and the desktop keeps its own until they come back.
    private func attach(
        _ output: ConnectedOutput, _ want: Desired, asOf started: UInt64
    ) async -> Bool {
        // An output joining for the first time takes its home beside the
        // desktop as it stands, before the output itself is in it.
        let home =
            records[output.id]?.home ?? rememberedHomes[output.id]
            ?? server.layout.automaticPlacement()
        var want = want
        want.position = want.position ?? home
        var state = resolvedState(output, want, previous: records[output.id]?.state)
        let attachment = Self.attachment(for: state, want)
        var failure: OutputAttachFailure?
        do {
            try await backend.attach(output, attachment)
        } catch {
            failure = error
        }
        guard cancellations == started else { return false }
        if case .hdrUnavailable(let reason) = failure {
            // The connector or the device cannot show HDR10: run in SDR.
            noteHDRFailure(output, "HDR10 is unavailable: \(reason)")
            return await attach(output, want, asOf: started)
        }
        if let failure {
            logRuntime(
                "output topology: \(output.name) failed to attach: \(failure.description)")
            withdraw(output.id)
            state.enabled = false
            records[output.id] = Record(
                hardware: output, state: state, attachment: nil, attachFailure: failure,
                home: records[output.id]?.home)
            return true
        }
        state.adaptiveSync = backend.adaptiveSyncEnabled(outputID: output.id)
        rememberedHomes[output.id] = nil
        records[output.id] = Record(
            hardware: output, state: state, attachment: attachment, attachFailure: nil,
            home: home)
        show(state)
        return true
    }

    /// Apply a shown output's state to the layout and the Wayland
    /// advertisement.
    private func show(_ state: OutputState) {
        server.applyDisplay(state)
        waylandRuntime.applyOutput(state)
    }

    /// Take an output out of the desktop, in one order whatever the reason:
    /// gesture policy, output-bound protocol state, window migration, then the
    /// Wayland global. The backend has already retired it.
    private func withdraw(_ id: DisplayID) {
        guard server.layout.display(id: id) != nil else { return }
        server.policy?.gestureOutputWillRemove(id)
        _ = waylandRuntime.prepareOutputRemoval(id)
        _ = windowManager.removeOutput(id)
        waylandRuntime.finishOutputRemoval(id)
    }

    /// Whether the backend drives `new` on a different pipeline than `old`,
    /// which only a modeset changes. A changed mode is the attachment's.
    private static func pipelineChanged(_ old: ConnectedOutput, _ new: ConnectedOutput) -> Bool {
        old.crtcID != new.crtcID
            || old.primaryPlaneID != new.primaryPlaneID
            || old.cursorPlaneID != new.cursorPlaneID
    }

    /// Take the bindings the backend confirmed. What an output's old binding
    /// still owes settles nothing on its new one.
    private func adoptBindings(_ confirmed: [DisplayID: UInt64]) {
        let nowNs = backend.time.nowNs
        for display in server.layout.displays where bindings[display.id] != confirmed[display.id] {
            display.clock.rebound(nowNs: nowNs)
        }
        bindings = confirmed
        waylandRuntime.appliedOutputBindings(confirmed)
    }

    private func refreshDerivedOutputState() {
        let previousAvailability = server.outputAvailability
        let nextAvailability: OutputAvailability =
            records.values.contains(where: \.isShown) ? .available : .suspendedNoOutputs
        server.transitionOutputAvailability(to: nextAvailability)

        guard nextAvailability == .available else {
            frameDemand.suspendForNoOutputs()
            return
        }
        if previousAvailability == .suspendedNoOutputs {
            frameDemand.resumeForOutputs()
        }
        frameDemand.requestFrame(reason: .outputChange)
    }
}

/// Why an output cannot run the mode it is asked for.
package enum OutputModeFailure: Error, Equatable, Sendable, CustomStringConvertible {
    /// The display lists no such timing, and the request is not custom.
    case notListed(OutputMode, listed: [ConnectorMode])
    /// No CVT timing fits the size and refresh.
    case noTiming(OutputMode)

    package var description: String {
        switch self {
        case .notListed(let mode, let listed):
            "\(Self.name(mode)) is not a mode the display lists "
                + "(\(listed.map(\.description).joined(separator: ", "))); "
                + "set \"custom\": true to generate it"
        case .noTiming(let mode):
            "no CVT timing exists for \(Self.name(mode))"
        }
    }

    private static func name(_ mode: OutputMode) -> String {
        "\(mode.width)x\(mode.height)" + (mode.refresh.map { "@\($0)Hz" } ?? "")
    }
}

extension DisplayMode {
    init(_ mode: ConnectorMode) {
        self.init(
            pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight,
            refreshMhz: mode.refreshMhz)
    }
}
