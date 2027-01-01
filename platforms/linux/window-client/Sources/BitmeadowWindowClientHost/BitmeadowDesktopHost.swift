#if os(Linux)
import Dispatch
package import AppHostBundle
public import BitmeadowRendering
import BitmeadowDiagnostics
package import LinuxReactor
package import RenderModel
package import BitmeadowUI
public import BitmeadowWindowClientContracts
package import WindowClientRender
public import BitmeadowWindowClientWayland

public struct BitmeadowDesktopHostConfiguration: Sendable, Equatable {
    public var waylandSocketName: String?
    public var connectedWaylandFileDescriptor: Int32?
    public var enableVulkanValidation: Bool
    public var reactorQueueDepth: UInt32

    public init(
        waylandSocketName: String? = nil,
        connectedWaylandFileDescriptor: Int32? = nil,
        enableVulkanValidation: Bool = false,
        reactorQueueDepth: UInt32 = 256
    ) {
        self.waylandSocketName = waylandSocketName
        self.connectedWaylandFileDescriptor =
            connectedWaylandFileDescriptor
        self.enableVulkanValidation = enableVulkanValidation
        self.reactorQueueDepth = reactorQueueDepth
    }
}

/// The public Linux desktop host boundary.
///
/// This object owns one process-local Wayland connection, Linux reactor,
/// retained scene store, application host bundle, text system, and renderer.
/// Product frameworks compose policy and views around this host; they do not
/// construct client protocol or presentation implementations themselves.
@MainActor
public final class BitmeadowDesktopHost {
    package let wayland: BitmeadowDesktopConnection
    package let reactor: LinuxHostReactor
    package let resourceHost: SwiftResourceHost
    package let retainedStore: RetainedTreeStore
    package let applicationHost: BitmeadowAppHostBundle
    package let textSystem: TextSystem
    package let renderer: BitmeadowWindowClientRenderEngine

    public var capabilities: [BitmeadowDesktopCapabilityKind: BitmeadowDesktopCapability] {
        wayland.capabilities
    }

    public var onLifecycleEvent: ((BitmeadowDesktopLifecycleEvent) -> Void)?
    {
        get { wayland.onLifecycleEvent }
        set { wayland.onLifecycleEvent = newValue }
    }

    public func capability(
        for kind: BitmeadowDesktopCapabilityKind
    ) -> BitmeadowDesktopCapability? {
        wayland.capability(for: kind)
    }

    public func createWindow(
        configuration: BitmeadowDesktopWindowConfiguration
    ) throws(BitmeadowDesktopWindowError) -> BitmeadowDesktopWindow {
        try wayland.createWindow(configuration: configuration)
    }

    public func createPopup(
        parent: BitmeadowDesktopWindow,
        configuration: BitmeadowDesktopPopupConfiguration
    ) throws(BitmeadowDesktopWindowError) -> BitmeadowDesktopPopup {
        try wayland.createPopup(
            parent: parent,
            configuration: configuration)
    }

    public func createSubsurface(
        parent: BitmeadowDesktopWindow,
        configuration: BitmeadowDesktopSubsurfaceConfiguration = .init()
    ) throws(BitmeadowDesktopWindowError) -> BitmeadowDesktopSubsurface {
        try wayland.createSubsurface(
            parent: parent,
            configuration: configuration)
    }

    public func createSubsurface(
        parent: BitmeadowDesktopSubsurface,
        configuration: BitmeadowDesktopSubsurfaceConfiguration = .init()
    ) throws(BitmeadowDesktopWindowError) -> BitmeadowDesktopSubsurface {
        try wayland.createSubsurface(
            parent: parent,
            configuration: configuration)
    }

    /// Run a standalone desktop process on the main thread. Call this from
    /// a synchronous entry point and construct the host inside `body`.
    /// The process exits with the status returned by `body`.
    public static func runMainLoop(
        _ body: @escaping @MainActor () async -> Int32
    ) -> Never {
        LinuxMainRunLoop.run(body)
    }

    /// Connect and await the initial Wayland globals before creating the renderer.
    /// Call from the desktop main loop. Returns nil outside that loop, on
    /// cancellation, connection failure, startup timeout or device failure.
    /// An inherited display descriptor transfers to the host on entry.
    public init?(
        configuration: BitmeadowDesktopHostConfiguration = .init(),
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) async {
        let wayland: BitmeadowDesktopConnection?
        if let descriptor =
            configuration.connectedWaylandFileDescriptor
        {
            wayland = BitmeadowDesktopConnection(connectedFileDescriptor: descriptor)
        } else {
            wayland = BitmeadowDesktopConnection(
                socketName: configuration.waylandSocketName)
        }
        let log = BitmeadowLogger(subsystem: "desktop-host")
        guard let wayland else {
            log.error("cannot connect to the Wayland compositor")
            return nil
        }
        guard LinuxMainRunLoop.isRunning else {
            log.error("desktop startup requires the Linux main run loop")
            return nil
        }
        let reactor: LinuxHostReactor
        do {
            reactor = try LinuxHostReactor(queueDepth: configuration.reactorQueueDepth)
        } catch {
            log.error("cannot create the host reactor: \(error)")
            return nil
        }

        // A chatty peer must not extend startup by sending unrelated events.
        let deadline = DispatchTime.now() + .seconds(5)
        let ready = await wayland.bootstrap { fd, events in
            let now = DispatchTime.now()
            guard now < deadline else { return nil }
            let display = LinuxReactorInterest(token: 0, fileDescriptor: fd, events: events)
            guard
                let batch = try? await reactor.wait(
                    interests: [display],
                    timeoutNanoseconds: deadline.uptimeNanoseconds - now.uptimeNanoseconds),
                !batch.didReachDeadline
            else { return nil }
            var returned: Int16 = 0
            for event in batch.events where event.token == display.token {
                guard event.failureCode == nil else { return nil }
                returned |= event.returnedEvents
            }
            return returned
        }
        guard ready else {
            log.error("Wayland registry startup did not complete")
            return nil
        }

        let resourceHost = SwiftResourceHost()
        let retainedStore = RetainedTreeStore(resourceHost: resourceHost)
        let applicationHost = BitmeadowAppHostBundle(
            resourceHost: resourceHost)
        guard
            let renderer = await BitmeadowWindowClientRenderEngine(
                connection: wayland,
                enableValidation: configuration.enableVulkanValidation,
                store: retainedStore,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else {
            log.error("no Vulkan device presents to the Wayland compositor's surfaces")
            return nil
        }

        self.wayland = wayland
        self.reactor = reactor
        self.resourceHost = resourceHost
        self.retainedStore = retainedStore
        self.applicationHost = applicationHost
        self.textSystem = renderer.textSystem
        self.renderer = renderer
    }
}
#endif
