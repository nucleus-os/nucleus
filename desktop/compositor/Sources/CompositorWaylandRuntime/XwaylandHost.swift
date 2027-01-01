import CompositorServerTypes
import CompositorXwayland
// Xwayland integration manager. Owns the X11 display sockets (XwaylandDisplay), the Xwayland
// subprocess (XwaylandProcess), and the in-process window manager (XwaylandXWM).
//
// The compositor reactor loop (CompositorRuntime) drives this through the
// bitmeadow_xwm_host_* crossings: bring-up binds the display + exports DISPLAY; the
// xwayland_listen token's first-client edge spawns Xwayland; the xwayland_ready token
// hands the WM fd to the XWM; the xwayland_xwm token pumps XCB events. The live XWM is
// reachable for the router's reverse crossings (configure, set_serial) via
// the owning RouterHost's `xwaylandHost`.

internal import Tracy
import Glibc
import BitmeadowDiagnostics
internal import CompositorServer
import WaylandServer

private func traceXwayland(_ observation: XwaylandObservation) {
    guard Trace.enabled else { return }
    func ns(_ duration: Duration) -> Int64 {
        let parts = duration.components
        return parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000
    }
    switch observation {
    case .queueDepth(let count): Trace.plot("Xwayland queued commands", Int64(count))
    case .setup(let elapsed): Trace.plot("Xwayland setup (ns)", ns(elapsed))
    case .command(let elapsed): Trace.plot("Xwayland command (ns)", ns(elapsed))
    case .flush(let elapsed): Trace.plot("Xwayland flush (ns)", ns(elapsed))
    case .delivery(let elapsed): Trace.plot("Xwayland actor delivery (ns)", ns(elapsed))
    }
}

@MainActor
final class XwaylandHost {
    private let routerDisplay: WaylandDisplay
    private let driver: any XwaylandWindowDriver
    private let coordinates: XwaylandCoordinates
    private let selection: any ClipboardSelection & DragExchange
    private let executablePath: String
    private let traceEnabled: Bool
    private let runtimeDirectory: XwaylandRuntimeDirectory
    var display: XwaylandDisplay?
    var process: XwaylandProcess?
    var xwm: XwaylandXWM?
    private var processActive = false

    init(
        routerDisplay: WaylandDisplay, driver: any XwaylandWindowDriver,
        coordinates: XwaylandCoordinates,
        selection: any ClipboardSelection & DragExchange,
        executablePath: String,
        traceEnabled: Bool,
        runtimeDirectory: XwaylandRuntimeDirectory
    ) {
        self.routerDisplay = routerDisplay
        self.driver = driver
        self.coordinates = coordinates
        self.selection = selection
        self.executablePath = executablePath
        self.traceEnabled = traceEnabled
        self.runtimeDirectory = runtimeDirectory
    }

    /// Claim a display slot, bind sockets, export DISPLAY, and arm first-client
    /// detection. Returns false if no display could be bound (X11 unavailable).
    func bringUp() -> Bool {
        guard let d = XwaylandDisplay.bind() else { return false }
        display = d
        d.startListening()
        unsafe setenv("DISPLAY", ":\(d.number)", 1)  // export for compositor children
        return true
    }

    var abstractFd: Int32 { display?.abstractFd ?? -1 }
    var fsFd: Int32 { display?.fsFd ?? -1 }

    /// First-client edge on a listen socket → spawn Xwayland. Returns true if `fd`
    /// was one of our listen sockets (the loop then stops polling it).
    func handleDisplayReadable(_ fd: Int32) -> Bool {
        guard let d = display, d.isFirstClient(fd) else { return false }
        spawnServer(on: d)
        return true
    }

    private func spawnServer(on d: XwaylandDisplay) {
        guard !processActive else { return }
        let p = XwaylandProcess(
            connect: { [coordinates, display = routerDisplay] fd in
                guard let peer = display.createManagedClient(fd: WaylandOwnedFileDescriptor(fd))
                else { return nil }
                coordinates.client = peer
                return { peer.destroy() }
            },
            executablePath: executablePath,
            runtimeDirectory: runtimeDirectory,
            traceEnabled: traceEnabled)
        if p.spawn(displayNum: d.number, abstractFd: d.abstractFd, fsFd: d.fsFd) {
            process = p
            processActive = true
        }
    }

    /// The X server is gone, or of no use: release its window manager, whose
    /// windows leave the desktop, and its process. One that `ran` starts
    /// again for the next X client. One that never became ready is not tried
    /// again, since the client that woke it still waits and would wake it
    /// without end.
    private func serverEnded(ran: Bool) {
        xwm = nil
        process = nil
        guard ran, let display else { return }
        processActive = false
        display.startListening()
        // A client that connected as the server was leaving woke nobody.
        if display.hasWaitingClient {
            display.stopListening()
            spawnServer(on: display)
        }
    }

    /// The readiness pipe fd, polled until Xwayland reports its display number.
    func readyFd() -> Int32? { processActive ? process?.readyFd() : nil }
    func traceFd() -> Int32? { processActive ? process?.traceFd() : nil }
    func drainTrace() -> Bool { process?.drainTrace() ?? false }
    var traceDroppedBytes: UInt64 {
        process?.traceDroppedBytes ?? 0
    }

    /// Xwayland is ready: take the WM fd and bring the XWM up.
    func handleReadyReadable() {
        guard let p = process else { return }
        let log = BitmeadowLogger(subsystem: "xwayland")
        switch p.pollStartup() {
        case .pending:
            return
        case .failed:
            log.warning("the X server exited before it was ready: no X11 support")
            serverEnded(ran: false)
        case .ready(let wmFd):
            guard
                let x = XwaylandXWM(
                    wmFd: wmFd, driver: driver, dataDevice: selection, observe: traceXwayland)
            else {
                log.warning(
                    "the X server is ready but its window manager could not connect:"
                        + " no X11 support")
                serverEnded(ran: false)
                return
            }
            xwm = x
        }
    }

    /// The delivery socket stays stable through handshake and event service.
    func xwmFd() -> Int32? { xwm?.pollFd }

    /// A failed handshake follows the same retry policy as a failed spawn.
    func dispatch() -> Bool {
        guard xwm != nil else { return false }
        if xwm?.dispatchReadable() == true { return true }
        BitmeadowLogger(subsystem: "xwayland").info("the X server exited")
        serverEnded(ran: xwm?.connectedToServer == true)
        return false
    }

    /// The Wayland client the X server connected as, while it runs.
    var clientID: WaylandClientID? { coordinates.client?.identity }

    /// Re-publish DPI/desktop state after a fractional-scale or layout change.
    func updateScale() { xwm?.refreshDesktopState() }

    /// The parts release in reverse order of bring-up: the window manager
    /// disconnects from the X server before the server is terminated, and the
    /// display number is given up last.
    isolated deinit {
        xwm = nil
        process = nil
        display = nil
    }
}

// ── composition-root lifecycle ────────────────────────────────────────────────

extension WaylandRuntime {
    package func bringUpXwayland(
        executablePath: String,
        traceEnabled: Bool
    ) -> Bool {
        guard
            let runtimeDirectory =
                try? XwaylandRuntimeDirectory
                .openFromEnvironment()
        else {
            return false
        }
        let xwaylandHost = XwaylandHost(
            routerDisplay: host.runtime.router.display, driver: host.runtime.xwaylandDriver,
            coordinates: host.runtime.compositor.xwayland,
            selection: host.runtime.dataDevice,
            executablePath: executablePath,
            traceEnabled: traceEnabled,
            runtimeDirectory: runtimeDirectory)
        guard xwaylandHost.bringUp() else { return false }
        host.attach(xwayland: xwaylandHost)
        return true
    }

    /// The number of the X11 display Xwayland serves, or nil without one.
    package var x11DisplayNumber: Int32? {
        host.xwaylandHost?.display.map { Int32($0.number) }
    }

    package var xwaylandAbstractFileDescriptor: Int32 {
        host.xwaylandHost?.abstractFd ?? -1
    }

    package var xwaylandFilesystemFileDescriptor: Int32 {
        host.xwaylandHost?.fsFd ?? -1
    }

    package func xwaylandDisplayReadable(_ fileDescriptor: Int32) -> Bool {
        host.xwaylandHost?.handleDisplayReadable(fileDescriptor) ?? false
    }

    package var xwaylandReadyFileDescriptor: Int32 {
        host.xwaylandHost?.readyFd() ?? -1
    }

    package var xwaylandTraceFileDescriptor: Int32 {
        host.xwaylandHost?.traceFd() ?? -1
    }

    package func drainXwaylandTrace() -> Bool {
        host.xwaylandHost?.drainTrace() ?? false
    }

    package var xwaylandTraceDroppedBytes: UInt64 {
        host.xwaylandHost?.traceDroppedBytes ?? 0
    }

    package func xwaylandReadyReadable() {
        host.xwaylandHost?.handleReadyReadable()
    }

    package var xwaylandWindowManagerFileDescriptor: Int32 {
        host.xwaylandHost?.xwmFd() ?? -1
    }

    package func dispatchXwaylandWindowManager() -> Bool {
        host.xwaylandHost?.dispatch() ?? false
    }

    /// The pipes of clipboard and drag transfers between X and Wayland clients
    /// that wait to be read or written, each with the poll events it waits for.
    package var xwaylandTransferPipes: [(fileDescriptor: Int32, events: Int16)] {
        host.xwaylandHost?.xwm?.transfers?.pipeInterests ?? []
    }

    /// A transfer's pipe can be read, written, or was closed.
    package func xwaylandTransferPipeReady(_ fileDescriptor: Int32) {
        host.xwaylandHost?.xwm?.transfers?.pipeReady(fileDescriptor)
    }

    /// When the transfer or drop that has waited longest ends for want of
    /// progress, or nil with none in flight.
    package var xwaylandTransferDeadlineNs: UInt64? {
        host.xwaylandHost?.xwm?.nextDeadlineNs
    }

    /// End the transfers and drops that have stalled past their limit.
    package func expireXwaylandTransfers(nowNs: UInt64) {
        host.xwaylandHost?.xwm?.expire(nowNs: nowNs)
    }

    /// End X11 support: the window manager disconnects, the X server is
    /// terminated, and the display number is released.
    package func shutdownXwayland() {
        host.attach(xwayland: nil)
    }
}
