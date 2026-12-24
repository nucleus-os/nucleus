package import CompositorServer
internal import CompositorServerTypes
internal import NucleusGraphics
import Tracy

package enum ConfigureReason: UInt32, Sendable {
    case initialMap = 1
    case resize = 2
    case move = 3
    case tile = 4
    case restore = 5
    case fullscreen = 6
    case maximize = 7
    case outputMigration = 8
    case xwaylandStateRequest = 9
    case focusState = 10
}

package struct ConfigureRequest: Sendable, Equatable {
    package var windowID: UInt64
    package var reason: ConfigureReason
    package var targetRect: WindowRect?
    package var targetOutputID: DisplayID?
    package var activated: Bool
    package var resizing: Bool
    package var tileEdges: TileEdges

    package init(
        windowID: UInt64,
        reason: ConfigureReason,
        targetRect: WindowRect? = nil,
        targetOutputID: DisplayID? = nil,
        activated: Bool = false,
        resizing: Bool = false,
        tileEdges: TileEdges = TileEdges()
    ) {
        self.windowID = windowID
        self.reason = reason
        self.targetRect = targetRect
        self.targetOutputID = targetOutputID
        self.activated = activated
        self.resizing = resizing
        self.tileEdges = tileEdges
    }
}

package struct ConfigurePlan: Sendable, Equatable {
    package var shouldConfigure: Bool
    package var shouldPresent: Bool
    package var isRedundant: Bool
    package var targetRect: WindowRect
    package var stateMask: XdgStateMask
    package var activeMaximized: Bool
    package var activeFullscreen: Bool
    package var specialOutputID: DisplayID?
    package var layoutOutputID: DisplayID?
    /// Whether the window eases to the planned frame once the client answers.
    /// Direct manipulation and redundant plans land without motion.
    package var animates: Bool
    package var clearRequestedSpecial: Bool
}

package struct ConfigureCommitReport: Sendable, Equatable {
    package var windowID: UInt64
    package var ackedSerial: UInt32
    package var commitSequence: UInt64
    package var bufferAttached: Bool
    package var hasBuffer: Bool
    package var committedWidth: UInt32
    package var committedHeight: UInt32
}

@MainActor
extension WindowManager {
    package func planConfigure(_ request: ConfigureRequest) -> ConfigurePlan? {
        Trace.zone("window_manager.plan_configure", color: Trace.Color.blue) {
            Trace.plot("swift.window_manager.configure_reason", UInt64(request.reason.rawValue))
            guard let window = server.window(id: request.windowID) else { return nil }
            normalizeOutputState(window: window)

            if request.reason == .tile {
                return planTileConfigure(window: window, request: request)
            }

            if request.reason == .resize || request.reason == .move {
                return planDirectConfigure(window: window, request: request)
            }

            let requested = server.spaces.requestedSpecialMode(for: window)
            let wasSpecial = window.activeFullscreen || window.activeMaximized
            let specialOutputID = server.spaces.resolveSpecialOutputID(
                for: window,
                layout: server.layout,
                nextActiveFullscreen: requested.activeFullscreen,
                nextActiveMaximized: requested.activeMaximized
            )

            if requested.willSpecial && !wasSpecial {
                window.restoreRect = window.frame
                window.restoreOutputID =
                    server.spaces.fallbackOutput(
                        for: window, layout: server.layout)?.id
            } else if !requested.willSpecial, let restore = window.restoreRect {
                guard
                    let fallback = server.spaces.fallbackOutput(
                        for: window, layout: server.layout
                    )
                else {
                    return nil
                }
                let restoreOutput = server.spaces.validOutputID(
                    window.restoreOutputID, layout: server.layout)
                if restoreOutput == nil {
                    window.restoreRect = server.spaces.translateRectToOutput(
                        restore,
                        fromOutputID: window.restoreOutputID,
                        fromUsable: nil,
                        toOutput: fallback,
                        toUsable: usableArea(for: fallback),
                        layout: server.layout
                    )
                    window.restoreOutputID = fallback.id
                }
            }

            guard
                let targetRect = request.targetRect
                    ?? desiredConfigureRect(
                        for: window
                    )
            else {
                return nil
            }
            let layoutOutputID =
                specialOutputID ?? window.currentOutputID ?? window.preferredOutputID
            let stateMask = xdgStateMask(
                requestedMaximized: requested.activeMaximized,
                requestedFullscreen: requested.activeFullscreen,
                tileEdges: window.tileEdges,
                activated: request.activated,
                resizing: request.resizing
            )
            return ConfigurePlan(
                shouldConfigure: true,
                shouldPresent: window.mapped,
                isRedundant: false,
                targetRect: targetRect,
                stateMask: stateMask,
                activeMaximized: requested.activeMaximized,
                activeFullscreen: requested.activeFullscreen,
                specialOutputID: requested.willSpecial ? specialOutputID : nil,
                layoutOutputID: layoutOutputID,
                animates: true,
                clearRequestedSpecial: false
            )
        }
    }

    @discardableResult
    package func recordConfigureSent(windowID: UInt64, serial: UInt32, plan: ConfigurePlan)
        -> WindowPendingConfigure?
    {
        guard let window = server.window(id: windowID) else { return nil }
        let configure = WindowPendingConfigure(
            serial: serial,
            rect: plan.targetRect,
            activeMaximized: plan.activeMaximized,
            activeFullscreen: plan.activeFullscreen,
            resizing: plan.stateMask.contains(.resizing),
            specialOutputID: plan.specialOutputID)
        window.protocolState.queueConfigure(configure)
        return configure
    }

    package func reportConfigureAck(windowID: UInt64, ackedSerial: UInt32)
        -> WindowPendingConfigure?
    {
        server.window(id: windowID)?.consumeAckedConfigure(serial: ackedSerial)
    }

    package func reportConfigureCommit(_ report: ConfigureCommitReport) -> Bool {
        guard let window = server.window(id: report.windowID) else { return false }
        if !window.activeFullscreen && !window.activeMaximized {
            window.restoreRect = window.frame
            window.restoreOutputID = window.currentOutputID ?? window.preferredOutputID
        }
        return true
    }

    private func planTileConfigure(window: Window, request: ConfigureRequest) -> ConfigurePlan? {
        guard let targetRect = request.targetRect else { return nil }
        let samePending =
            window.protocolState.latest.map {
                $0.rect == targetRect && !$0.activeMaximized && !$0.activeFullscreen
                    && $0.specialOutputID == nil
            } ?? false
        let sameSettled = !window.protocolState.hasPending && window.frame == targetRect
        let noRequestedSpecial =
            !window.requestedMaximized && !window.requestedFullscreen && !window.activeMaximized
            && !window.activeFullscreen
        let redundant =
            window.tileEdges == request.tileEdges && noRequestedSpecial
            && (samePending || sameSettled)
        if redundant {
            return ConfigurePlan(
                shouldConfigure: false,
                shouldPresent: false,
                isRedundant: true,
                targetRect: targetRect,
                stateMask: xdgStateMask(
                    requestedMaximized: false,
                    requestedFullscreen: false,
                    tileEdges: request.tileEdges,
                    activated: request.activated,
                    resizing: request.resizing
                ),
                activeMaximized: false,
                activeFullscreen: false,
                specialOutputID: nil,
                layoutOutputID: request.targetOutputID ?? window.currentOutputID
                    ?? window.preferredOutputID,
                animates: false,
                clearRequestedSpecial: true
            )
        }

        window.tileEdges = request.tileEdges
        window.requestedMaximized = false
        window.requestedFullscreen = false
        window.fullscreenTarget = .automatic
        if let outputID = request.targetOutputID {
            window.currentOutputID = outputID
            window.preferredOutputID = outputID
        }
        return ConfigurePlan(
            shouldConfigure: true,
            shouldPresent: window.mapped,
            isRedundant: false,
            targetRect: targetRect,
            stateMask: xdgStateMask(
                requestedMaximized: false,
                requestedFullscreen: false,
                tileEdges: request.tileEdges,
                activated: request.activated,
                resizing: request.resizing
            ),
            activeMaximized: false,
            activeFullscreen: false,
            specialOutputID: nil,
            layoutOutputID: request.targetOutputID ?? window.currentOutputID
                ?? window.preferredOutputID,
            animates: true,
            clearRequestedSpecial: true
        )
    }

    private func planDirectConfigure(window: Window, request: ConfigureRequest) -> ConfigurePlan? {
        guard let targetRect = request.targetRect else { return nil }
        if request.reason == .move || request.reason == .resize {
            window.tileEdges = TileEdges()
        }
        if let outputID = request.targetOutputID {
            window.currentOutputID = outputID
            window.preferredOutputID = outputID
        }
        let samePending =
            window.protocolState.latest.map {
                $0.rect == targetRect && $0.resizing == request.resizing
            } ?? false
        return ConfigurePlan(
            shouldConfigure: !samePending,
            shouldPresent: false,
            isRedundant: samePending,
            targetRect: targetRect,
            stateMask: xdgStateMask(
                requestedMaximized: false,
                requestedFullscreen: false,
                tileEdges: window.tileEdges,
                activated: request.activated,
                resizing: request.resizing
            ),
            activeMaximized: false,
            activeFullscreen: false,
            specialOutputID: nil,
            layoutOutputID: request.targetOutputID ?? window.currentOutputID
                ?? window.preferredOutputID,
            animates: false,
            clearRequestedSpecial: false
        )
    }

    private func normalizeOutputState(window: Window) {
        guard
            let fallback = server.spaces.fallbackOutput(
                for: window, layout: server.layout
            )
        else {
            window.currentOutputID = nil
            window.preferredOutputID = nil
            window.specialOutputID = nil
            if case .output = window.fullscreenTarget {
                window.fullscreenTarget = .automatic
            }
            return
        }
        if server.spaces.validOutputID(window.currentOutputID, layout: server.layout) == nil {
            window.currentOutputID = fallback.id
        }
        if server.spaces.validOutputID(window.preferredOutputID, layout: server.layout) == nil {
            window.preferredOutputID = fallback.id
        }
        if window.isManagedAppWindow(),
            let restore = window.restoreRect,
            server.spaces.validOutputID(window.restoreOutputID, layout: server.layout) == nil
        {
            window.restoreRect = server.spaces.translateRectToOutput(
                restore,
                fromOutputID: window.restoreOutputID,
                fromUsable: nil,
                toOutput: fallback,
                toUsable: usableArea(for: fallback),
                layout: server.layout
            )
            window.restoreOutputID = fallback.id
        }
        if window.isManagedAppWindow(),
            server.spaces.validOutputID(window.specialOutputID, layout: server.layout) == nil,
            window.activeFullscreen || window.requestedFullscreen || window.activeMaximized
                || window.requestedMaximized
        {
            window.specialOutputID = fallback.id
        }
        if case .output(let outputID) = window.fullscreenTarget,
            server.spaces.validOutputID(outputID, layout: server.layout) == nil
        {
            window.fullscreenTarget = .output(fallback.id)
        }
    }

    private func desiredConfigureRect(for window: Window) -> WindowRect? {
        guard
            let placement = server.spaces.placementOutput(
                for: window, layout: server.layout, fullscreen: false
            ),
            let fullscreenOutput = server.spaces.placementOutput(
                for: window, layout: server.layout, fullscreen: true
            )
        else {
            return nil
        }
        return server.spaces.desiredLayoutRect(
            for: window,
            rects: LayoutRects(
                fullscreen: server.spaces.fullscreenLayoutRect(for: fullscreenOutput),
                maximized: server.spaces.maximizedLayoutRect(
                    for: placement, usable: usableArea(for: placement)),
                default: server.spaces.defaultWindowRect(
                    for: placement, usable: usableArea(for: placement))
            )
        )
    }

    func usableArea(for display: Display) -> UsableArea {
        let full = UsableArea(
            x: 0,
            y: 0,
            w: Int32(display.state.wholePointSize.width),
            h: Int32(display.state.wholePointSize.height)
        )
        // Subtract the output's layer-shell exclusive zones (shell topbar/dock)
        // so maximize, default placement, and centering land in the real work
        // area — the same zones the Xwayland `_NET_WORKAREA` and overlay bounds
        // already reserve.
        let zones = layerShellPolicy.recalcZones(outputID: display.id) ?? LayerExclusiveZones()
        return full.applying(layerZones: zones)
    }

    /// Apply the complete server/window-policy side of output removal. Migration
    /// runs while both the departing and fallback geometries are still queryable;
    /// only then are the display and its workspaces removed.
    @discardableResult
    package func removeOutput(_ outputID: DisplayID) -> Bool {
        guard let removed = server.layout.display(id: outputID) else { return false }
        let fallbackID = server.layout.fallbackDisplayIDForRemoval(outputID)
        let fallback = fallbackID.flatMap { server.layout.display(id: $0) }
        let plan = OutputMigrationPlan(
            removedOutputID: outputID,
            fallbackOutputID: fallbackID,
            removedUsable: usableArea(for: removed),
            fallbackUsable: fallback.map(usableArea(for:)),
            fullscreenRect: fallback.map {
                server.spaces.fullscreenLayoutRect(for: $0)
            },
            maximizedRect: fallback.map {
                server.spaces.maximizedLayoutRect(
                    for: $0, usable: usableArea(for: $0))
            })
        server.inputControl?.displayWillRemove(hasFallbackDisplay: fallback != nil)
        for window in server.windows.windows {
            _ = migrateOffOutput(windowID: window.id, plan: plan)
        }
        server.removeDisplay(outputID)
        return true
    }

    /// Center a floating window's committed size for its first placement: over
    /// its parent for a dialog/transient with a mapped parent, otherwise on its
    /// output's usable area. Returns nil when the window owns its placement
    /// (fullscreen / maximized), so the caller keeps the configured rect, unless
    /// that is to be the frame it `returns` to from there.
    package func centeredFirstMapRect(
        windowID: UInt64, contentWidth: Double, contentHeight: Double, returns: Bool = false
    ) -> WindowRect? {
        guard let window = server.window(id: windowID) else { return nil }
        if !returns,
            window.requestedFullscreen || window.requestedMaximized || window.activeFullscreen
                || window.activeMaximized
        {
            return nil
        }
        let w = max(1, contentWidth)
        let h = max(1, contentHeight)
        // Center the frame (content + chrome insets), not the bare content, so a
        // decorated window sits centered including its titlebar/border. Only the
        // origin is consumed; the returned size is the content extent.
        let insets = window.chromeInsets
        let frameW = w + insets.horizontal
        let frameH = h + insets.vertical
        if let parentID = window.parentWindowID,
            let parent = server.window(id: parentID),
            parent.mapped
        {
            let p = parent.frame
            return WindowRect(
                x: p.x + ((p.width - frameW) / 2).rounded(.down),
                y: p.y + ((p.height - frameH) / 2).rounded(.down),
                width: w,
                height: h
            )
        }
        guard
            let output = server.spaces.placementOutput(
                for: window, layout: server.layout, fullscreen: false
            )
        else {
            return WindowRect(x: 0, y: 0, width: w, height: h)
        }
        let usable = usableArea(for: output)
        let maxX = max(0, Double(usable.w) - frameW)
        let maxY = max(0, Double(usable.h) - frameH)
        return WindowRect(
            x: output.logicalRect.x + Double(usable.x) + (maxX / 2).rounded(.down),
            y: output.logicalRect.y + Double(usable.y) + (maxY / 2).rounded(.down),
            width: w,
            height: h
        )
    }

    /// Where the frame of a window opens whose client chose its position: there,
    /// but with its top edge in the work area, where the menu bar leaves the
    /// titlebar in reach, as macOS constrains a window to its screen. One that
    /// would not show in the work area at all opens where any other would. Nil
    /// when the window has no output.
    package func constrainedFirstMapRect(windowID: UInt64) -> WindowRect? {
        guard let window = server.window(id: windowID),
            let output = server.spaces.placementOutput(
                for: window, layout: server.layout, fullscreen: false)
        else { return nil }
        let usable = usableArea(for: output)
        let minX = output.logicalRect.x + Double(usable.x)
        let minY = output.logicalRect.y + Double(usable.y)
        var frame = window.frame
        guard frame.x < minX + Double(usable.w), frame.x + frame.width > minX,
            frame.y < minY + Double(usable.h), frame.y + frame.height > minY
        else {
            let content = window.contentRect(forFrameRect: frame)
            return centeredFirstMapRect(
                windowID: windowID, contentWidth: content.width, contentHeight: content.height,
                returns: true
            ).map { WindowRect(x: $0.x, y: $0.y, width: frame.width, height: frame.height) }
        }
        frame.y = max(frame.y, minY)
        return frame
    }

    /// The frame a window that opened larger than its output's work area is
    /// sized to: as much of each dimension as the work area holds, kept where
    /// it opened as far as the work area allows. Nil when the window fits, is
    /// fullscreen or maximized, or has no output.
    package func fittedFirstMapRect(windowID: UInt64) -> WindowRect? {
        guard let window = server.window(id: windowID),
            !window.requestedFullscreen, !window.requestedMaximized,
            !window.activeFullscreen, !window.activeMaximized,
            let output = server.spaces.placementOutput(
                for: window, layout: server.layout, fullscreen: false)
        else { return nil }
        let usable = usableArea(for: output)
        let frame = window.frame
        let width = min(frame.width, Double(max(1, usable.w)))
        let height = min(frame.height, Double(max(1, usable.h)))
        guard width != frame.width || height != frame.height else { return nil }
        let minX = output.logicalRect.x + Double(usable.x)
        let minY = output.logicalRect.y + Double(usable.y)
        return WindowRect(
            x: min(max(frame.x, minX), minX + Double(usable.w) - width),
            y: min(max(frame.y, minY), minY + Double(usable.h) - height),
            width: width,
            height: height)
    }

    /// The size a window's content fits within on the output it will open
    /// on: that output's work area less the frame drawn around the content.
    /// A client told it before it first sizes itself opens wholly on its
    /// output. Nil while no output can take the window.
    package func contentBounds(windowID: UInt64) -> (width: Int32, height: Int32)? {
        guard let window = server.window(id: windowID),
            let output = server.spaces.placementOutput(
                for: window, layout: server.layout, fullscreen: false)
        else { return nil }
        let usable = usableArea(for: output)
        let insets = window.chromeInsets
        let width = Int32((Double(usable.w) - insets.left - insets.right).rounded(.down))
        let height = Int32((Double(usable.h) - insets.top - insets.bottom).rounded(.down))
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }
}
