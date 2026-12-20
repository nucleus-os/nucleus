import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager

@MainActor
extension InputDispatch {
    /// The output a workspace key acts on: the focused window's, else the one
    /// whose workspace was switched last, so a key leads back from an empty
    /// workspace.
    package func workspaceTargetOutput() -> UInt64 {
        let surface = keyboardFocusID()
        if surface != 0 {
            let output =
                windowDriver?.windowOutput(forSurfaceId: UInt32(truncatingIfNeeded: surface)) ?? 0
            if output != 0 { return output }
        }
        let layout = server.layout
        return server.spaces.lastSwitchedDisplayID ?? layout.primaryDisplayID()
            ?? layout.displays.first?.id ?? 0
    }

    package func raiseWindow(_ windowID: UInt64) {
        guard windowID != 0 else { return }
        if server.windows.raise(id: windowID) {
            RenderBridge.requestFrame(
                server: server,
                forWindowID: windowID)
        }
    }

    package func activateWorkspace(index: UInt32) {
        guard index != 0 else { return }
        let outputID = workspaceTargetOutput()
        guard outputID != 0 else { return }
        let server = server
        let spaceID = server.spaces.ensureWorkspace(onOutput: outputID, index: Int(index))
        guard spaceID != 0 else { return }
        if server.spaces.setActiveSpace(spaceID, forDisplay: outputID) {
            RenderBridge.requestFrame(server: server, outputId: outputID)
        }
    }

    /// Move the focused application window to another workspace of its output.
    /// A shell panel that holds the keyboard is on none and stays.
    package func moveFocusedWindowToWorkspace(index: UInt32) {
        guard index != 0 else { return }
        let surface = keyboardFocusID()
        guard surface != 0 else { return }
        let windowID =
            windowDriver?.windowId(forSurfaceId: UInt32(truncatingIfNeeded: surface)) ?? 0
        guard server.window(id: windowID)?.isManagedAppWindow() == true else { return }
        var outputID =
            windowDriver?.windowOutput(forSurfaceId: UInt32(truncatingIfNeeded: surface)) ?? 0
        if outputID == 0 { outputID = workspaceTargetOutput() }
        guard outputID != 0 else { return }
        let server = server
        let spaceID = server.spaces.ensureWorkspace(onOutput: outputID, index: Int(index))
        guard spaceID != 0 else { return }
        if server.spaces.assign(window: windowID, toSpace: spaceID) {
            RenderBridge.requestFrame(server: server, outputId: outputID)
        }
    }

}
