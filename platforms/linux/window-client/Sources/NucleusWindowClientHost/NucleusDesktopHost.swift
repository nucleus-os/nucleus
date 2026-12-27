#if os(Linux)
import Dispatch
package import AppHostBundle
public import NucleusRendering
import NucleusDiagnostics
package import LinuxReactor
package import RenderModel
package import NucleusUI
public import NucleusWindowClientContracts
package import WindowClientRender
public import NucleusWindowClientWayland

public struct NucleusDesktopHostConfiguration: Sendable, Equatable {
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
public final class NucleusDesktopHost {
    package let wayland: NucleusDesktopConnection
    package let reactor: LinuxHostReactor
    package let resourceHost: SwiftResourceHost
    package let retainedStore: RetainedTreeStore
    package let applicationHost: NucleusAppHostBundle
    package let textSystem: TextSystem
    package let renderer: NucleusWindowClientRenderEngine

    public var capabilities: [NucleusDesktopCapabilityKind: NucleusDesktopCapability] {
        wayland.capabilities
    }

    public var onLifecycleEvent: ((NucleusDesktopLifecycleEvent) -> Void)?
    {
        get { wayland.onLifecycleEvent }
        set { wayland.onLifecycleEvent = newValue }
    }

    public func capability(
        for kind: NucleusDesktopCapabilityKind
    ) -> NucleusDesktopCapability? {
        wayland.capability(for: kind)
    }

    public func createWindow(
        configuration: NucleusDesktopWindowConfiguration
    ) throws(NucleusDesktopWindowError) -> NucleusDesktopWindow {
        try wayland.createWindow(configuration: configuration)
    }

    public func createPopup(
        parent: NucleusDesktopWindow,
        configuration: NucleusDesktopPopupConfiguration
    ) throws(NucleusDesktopWindowError) -> NucleusDesktopPopup {
        try wayland.createPopup(
            parent: parent,
            configuration: configuration)
    }

    public func createSubsurface(
        parent: NucleusDesktopWindow,
        configuration: NucleusDesktopSubsurfaceConfiguration = .init()
    ) throws(NucleusDesktopWindowError) -> NucleusDesktopSubsurface {
        try wayland.createSubsurface(
            parent: parent,
            configuration: configuration)
    }

    public func createSubsurface(
        parent: NucleusDesktopSubsurface,
        configuration: NucleusDesktopSubsurfaceConfiguration = .init()
    ) throws(NucleusDesktopWindowError) -> NucleusDesktopSubsurface {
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
    public convenience init?(
        configuration: NucleusDesktopHostConfiguration = .init(),
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) async {
        await self.init(
            configuration: configuration, asyncRenderWakeSink: asyncRenderWakeSink, composer: nil)
    }

    /// The same, with `composer` drawing the frames of its windows.
    package init?(
        configuration: NucleusDesktopHostConfiguration = .init(),
        asyncRenderWakeSink: any AsyncRenderWakeSink, composer: WindowComposer?
    ) async {
        let wayland: NucleusDesktopConnection?
        if let descriptor =
            configuration.connectedWaylandFileDescriptor
        {
            wayland = NucleusDesktopConnection(connectedFileDescriptor: descriptor)
        } else {
            wayland = NucleusDesktopConnection(
                socketName: configuration.waylandSocketName)
        }
        let log = NucleusLogger(subsystem: "desktop-host")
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
        let applicationHost = NucleusAppHostBundle(
            resourceHost: resourceHost)
        guard
            let renderer = await NucleusWindowClientRenderEngine(
                connection: wayland,
                enableValidation: configuration.enableVulkanValidation,
                store: retainedStore,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink, composer: composer)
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
