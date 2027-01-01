// The desktop Wayland client policy over swift-wayland's typed client layer.

#if os(Linux)
import Glibc
package import BitmeadowWindowClientContracts
package import WaylandClient
package import WaylandClientDispatch
package import WaylandProtocolTypes
import WaylandProtocolsC

/// A live `wl_output` the desktop client can anchor surfaces to.
@MainActor
@safe package final class BitmeadowDesktopOutput {
    let proxy: WaylandProxy<WlOutputClient>
    package let registryName: UInt32
    package var logicalWidth: Int32 = 0
    package var logicalHeight: Int32 = 0
    package var logicalX: Int32 = 0
    package var logicalY: Int32 = 0
    package var scale: Int32 = 1
    package var name: String = ""
    package var refreshMillihertz: Int32 = 0
    var onChanged: (() -> Void)?

    init(
        proxy: WaylandProxy<WlOutputClient>,
        registryName: UInt32
    ) {
        self.proxy = proxy
        self.registryName = registryName
    }
}

@MainActor
package final class BitmeadowDesktopConnection {
    private let connection: WaylandConnection
    private var registry: WaylandRegistry?
    private var seatEventBroker: BitmeadowDesktopSeatEventBroker?

    package func synchronize() throws(WaylandProxyError) -> WaylandSync {
        try connection.synchronize()
    }

    package private(set) var compositor: WaylandProxy<WlCompositorClient>?
    package private(set) var subcompositor: WaylandProxy<WlSubcompositorClient>?
    package private(set) var shm: WaylandProxy<WlShmClient>?
    package private(set) var seat: WaylandProxy<WlSeatClient>?
    package private(set) var layerShell: WaylandProxy<ZwlrLayerShellV1Client>?
    package private(set) var foreignToplevel: WaylandProxy<ZwlrForeignToplevelManagerV1Client>?
    package private(set) var sessionLock: WaylandProxy<ExtSessionLockManagerV1Client>?
    package private(set) var screencopy: WaylandProxy<ZwlrScreencopyManagerV1Client>?
    package private(set) var viewporter: WaylandProxy<WpViewporterClient>?
    package private(set) var fractionalScale: WaylandProxy<WpFractionalScaleManagerV1Client>?
    package private(set) var xdgOutput: WaylandProxy<ZxdgOutputManagerV1Client>?
    package private(set) var textInputManager: WaylandProxy<ZwpTextInputManagerV3Client>?
    package private(set) var cursorShape: WaylandProxy<WpCursorShapeManagerV1Client>?
    package private(set) var pointerGestures: WaylandProxy<ZwpPointerGesturesV1Client>?
    package private(set) var tablet: WaylandProxy<ZwpTabletManagerV2Client>?
    package private(set) var dataControl: WaylandProxy<ExtDataControlManagerV1Client>?
    package private(set) var dataDeviceManager: WaylandProxy<WlDataDeviceManagerClient>?
    package private(set) var windowManagement: WaylandProxy<XdgWmBaseClient>?
    package private(set) var dmaBuf: WaylandProxy<ZwpLinuxDmabufV1Client>?
    package private(set) var drmSyncobj: WaylandProxy<WpLinuxDrmSyncobjManagerV1Client>?
    package private(set) var presentation: WaylandProxy<WpPresentationClient>?
    package private(set) var commitTiming: WaylandProxy<WpCommitTimingManagerV1Client>?
    /// The clock `wp_presentation` feedback is timed by, once announced.
    package private(set) var presentationClockID: UInt32?
    package private(set) var idleNotifier: WaylandProxy<ExtIdleNotifierV1Client>?
    package private(set) var alphaModifier: WaylandProxy<WpAlphaModifierV1Client>?
    private var colorManagerProxy: WaylandProxy<WpColorManagerV1Client>?
    /// The compositor's color manager and what it supports.
    package private(set) var colorManager: BitmeadowDesktopColorManager?
    /// The compositor's default DMA-BUF feedback, most preferred first.
    package private(set) var dmaBufTranches: [BitmeadowDesktopDmaBufTranche] = []
    package private(set) var dmaBufMainDevice: UInt64?
    private var dmaBufFeedback: BitmeadowDesktopDmaBufFeedback?

    package private(set) var outputs: [UInt32: BitmeadowDesktopOutput] = [:]
    package private(set) var capabilities:
        [BitmeadowDesktopCapabilityKind: BitmeadowDesktopCapability] =
            [:]

    package var onOutputsChanged: (() -> Void)?
    package var onGlobalChanged: ((BitmeadowDesktopCapabilityKind) -> Void)?
    package var onLifecycleEvent: ((BitmeadowDesktopLifecycleEvent) -> Void)?

    private var nextCapabilityGeneration: UInt64 = 1
    private var disconnected = false

    package convenience init?(socketName: String? = nil) {
        guard let connection = WaylandConnection(socket: socketName) else {
            return nil
        }
        self.init(connection: connection)
    }

    package convenience init?(connectedFileDescriptor: Int32) {
        guard let connection = WaylandConnection(fd: connectedFileDescriptor) else {
            return nil
        }
        self.init(connection: connection)
    }

    private init?(connection: WaylandConnection) {
        self.connection = connection

        let wanted: [AnyDesiredGlobal] = [
            singleton(
                WlCompositorClient.self,
                maximumVersion: 4,
                kind: .compositor,
                at: \.compositor),
            singleton(
                WlSubcompositorClient.self,
                maximumVersion: 1,
                kind: .subcompositor,
                at: \.subcompositor),
            singleton(
                WlShmClient.self,
                maximumVersion: 1,
                kind: .sharedMemory,
                at: \.shm),
            outputRequirement(),
            singleton(
                WlSeatClient.self,
                maximumVersion: 5,
                kind: .seat,
                at: \.seat),
            singleton(
                ZwlrLayerShellV1Client.self,
                maximumVersion: 4,
                kind: .layerShell,
                at: \.layerShell),
            singleton(
                ZwlrForeignToplevelManagerV1Client.self,
                maximumVersion: 3,
                kind: .foreignToplevel,
                at: \.foreignToplevel),
            singleton(
                ExtSessionLockManagerV1Client.self,
                maximumVersion: 1,
                kind: .sessionLock,
                at: \.sessionLock),
            singleton(
                ZwlrScreencopyManagerV1Client.self,
                maximumVersion: 3,
                kind: .screencopy,
                at: \.screencopy),
            singleton(
                WpViewporterClient.self,
                maximumVersion: 1,
                kind: .viewporter,
                at: \.viewporter),
            singleton(
                WpFractionalScaleManagerV1Client.self,
                maximumVersion: 1,
                kind: .fractionalScale,
                at: \.fractionalScale),
            singleton(
                ZxdgOutputManagerV1Client.self,
                maximumVersion: 3,
                kind: .outputDescription,
                at: \.xdgOutput),
            singleton(
                ZwpTextInputManagerV3Client.self,
                maximumVersion: 2,
                kind: .textInput,
                at: \.textInputManager),
            singleton(
                WpCursorShapeManagerV1Client.self,
                maximumVersion: 1,
                kind: .cursorShape,
                at: \.cursorShape),
            singleton(
                ZwpPointerGesturesV1Client.self,
                maximumVersion: 3,
                kind: .pointerGestures,
                at: \.pointerGestures),
            singleton(
                ZwpTabletManagerV2Client.self,
                maximumVersion: 1,
                kind: .tablet,
                at: \.tablet),
            singleton(
                ExtDataControlManagerV1Client.self,
                maximumVersion: 1,
                kind: .dataControl,
                at: \.dataControl),
            singleton(
                WlDataDeviceManagerClient.self,
                maximumVersion: 3,
                kind: .dataDevice,
                at: \.dataDeviceManager),
            singleton(
                XdgWmBaseClient.self,
                maximumVersion: 6,
                kind: .windowManagement,
                at: \.windowManagement),
            singleton(
                ZwpLinuxDmabufV1Client.self,
                maximumVersion: 5,
                kind: .dmaBuf,
                at: \.dmaBuf),
            singleton(
                WpLinuxDrmSyncobjManagerV1Client.self,
                maximumVersion: 1,
                kind: .drmSyncobj,
                at: \.drmSyncobj),
            singleton(
                WpPresentationClient.self,
                maximumVersion: 3,
                kind: .presentationTiming,
                at: \.presentation),
            singleton(
                WpCommitTimingManagerV1Client.self,
                maximumVersion: 1,
                kind: .commitTiming,
                at: \.commitTiming),
            singleton(
                ExtIdleNotifierV1Client.self,
                maximumVersion: 2,
                kind: .idleNotification,
                at: \.idleNotifier),
            singleton(
                WpAlphaModifierV1Client.self,
                maximumVersion: 1,
                kind: .alphaModifier,
                at: \.alphaModifier),
            singleton(
                WpColorManagerV1Client.self,
                maximumVersion: 3,
                kind: .colorManagement,
                at: \.colorManagerProxy),
        ]
        guard
            let registry = WaylandRegistry(
                connection,
                wanting: wanted)
        else {
            return nil
        }
        self.registry = registry
    }

    /// First discover globals, then observe initial events from the binds that
    /// discovery issued. Both barriers share the caller's startup deadline.
    package func bootstrap(
        wait: @MainActor (Int32, Int16) async -> Int16?
    ) async -> Bool {
        for _ in 0..<2 {
            guard !Task.isCancelled, let barrier = try? synchronize() else { return false }
            while barrier.result == .pending {
                guard !Task.isCancelled, let events = await wait(eventFD, Int16(POLLIN)),
                    !Task.isCancelled
                else { return false }
                guard events & Int16(POLLHUP | POLLERR | POLLNVAL) == 0, dispatchEvents() >= 0
                else {
                    markCompositorDisconnected()
                    return false
                }
            }
            guard barrier.result == .completed, !disconnected else { return false }
        }
        return !Task.isCancelled
    }

    isolated deinit {}

    package var eventFD: Int32 { connection.eventFD }
    package var transportError: Int32 { connection.displayError }

    package func dispatchEvents() -> Int32 {
        guard !disconnected else { return -1 }
        let result = connection.dispatchEvents()
        if result < 0 { markCompositorDisconnected() }
        return result
    }

    package func capability(
        for kind: BitmeadowDesktopCapabilityKind
    ) -> BitmeadowDesktopCapability? {
        capabilities[kind]
    }

    /// Whether the connection to the compositor closed.
    package var isCompositorDisconnected: Bool { disconnected }

    package func markCompositorDisconnected() {
        guard !disconnected else { return }
        disconnected = true
        for capability in capabilities.values {
            capability.invalidate()
        }
        capabilities.removeAll(keepingCapacity: false)
        onLifecycleEvent?(.compositorDisconnected)
    }

    package func createSurface()
        throws(WaylandProxyError) -> WaylandProxy<WlSurfaceClient>
    {
        guard let compositor else {
            throw .destroyed
        }
        return try compositor.createSurface()
    }

    private func singleton<Interface: WaylandClientInterface>(
        _ interface: Interface.Type,
        maximumVersion: UInt32,
        kind: BitmeadowDesktopCapabilityKind,
        at keyPath: ReferenceWritableKeyPath<
            BitmeadowDesktopConnection,
            WaylandProxy<Interface>?
        >
    ) -> DesiredGlobal<Interface> {
        DesiredGlobal(
            maximumVersion: maximumVersion,
            onBind: { [weak self] bound in
                guard let self,
                    self[keyPath: keyPath] == nil
                else {
                    return
                }
                self[keyPath: keyPath] = bound.proxy
                if kind == .seat, let seat = self.seat {
                    self.seatEventBroker =
                        try? BitmeadowDesktopSeatEventBroker(proxy: seat)
                }
                if kind == .presentationTiming, let presentation = self.presentation {
                    try? presentation.installListener(self)
                }
                if kind == .dmaBuf, let dmaBuf = self.dmaBuf {
                    self.bindDmaBufFeedback(dmaBuf)
                }
                if kind == .colorManagement, let proxy = self.colorManagerProxy {
                    self.colorManager = BitmeadowDesktopColorManager(proxy: proxy)
                }
                self.publishCapability(kind)
                self.onGlobalChanged?(kind)
            },
            onRemove: { [weak self] bound in
                guard let self,
                    self[keyPath: keyPath] === bound.proxy
                else {
                    return
                }
                self[keyPath: keyPath] = nil
                if kind == .seat {
                    self.seatEventBroker?.detach()
                    self.seatEventBroker = nil
                }
                if kind == .colorManagement {
                    self.colorManager = nil
                }
                if kind == .dmaBuf {
                    self.dmaBufFeedback = nil
                    self.dmaBufTranches = []
                    self.dmaBufMainDevice = nil
                }
                self.withdrawCapability(kind)
                self.onGlobalChanged?(kind)
            })
    }

    private func bindDmaBufFeedback(
        _ dmaBuf: WaylandProxy<ZwpLinuxDmabufV1Client>
    ) {
        guard let feedbackProxy = try? dmaBuf.getDefaultFeedback()
        else { return }
        let feedback = BitmeadowDesktopDmaBufFeedback(
            proxy: feedbackProxy,
            onTranchesChanged: { [weak self] tranches in
                self?.dmaBufTranches = tranches
                self?.onGlobalChanged?(.dmaBuf)
            },
            onMainDeviceChanged: { [weak self] device in
                self?.dmaBufMainDevice = device
                self?.onGlobalChanged?(.dmaBuf)
            })
        guard feedback.start() else { return }
        dmaBufFeedback = feedback
    }

    private func outputRequirement() -> DesiredGlobal<WlOutputClient> {
        DesiredGlobal(
            maximumVersion: 3,
            allowsMultiple: true,
            onBind: { [weak self] global in
                guard let self else { return }
                let output = BitmeadowDesktopOutput(
                    proxy: global.proxy,
                    registryName: global.name)
                output.onChanged = { [weak self] in
                    self?.onOutputsChanged?()
                }
                outputs[global.name] = output
                if outputs.count == 1 {
                    publishCapability(.output)
                }
                try? output.proxy.installListener(output)
                onOutputsChanged?()
            },
            onRemove: { [weak self] global in
                guard let self,
                    outputs[global.name]?.proxy === global.proxy
                else {
                    return
                }
                outputs[global.name] = nil
                if outputs.isEmpty {
                    withdrawCapability(.output)
                }
                onOutputsChanged?()
            })
    }

    private func publishCapability(_ kind: BitmeadowDesktopCapabilityKind) {
        capabilities[kind]?.invalidate()
        let capability = BitmeadowDesktopCapability(
            kind: kind,
            generation: nextCapabilityGeneration)
        nextCapabilityGeneration &+= 1
        capabilities[kind] = capability
        onLifecycleEvent?(.capabilityAvailable(capability))
    }

    private func withdrawCapability(_ kind: BitmeadowDesktopCapabilityKind) {
        guard let capability = capabilities.removeValue(forKey: kind) else {
            return
        }
        capability.invalidate()
        onLifecycleEvent?(
            .capabilityUnavailable(
                kind: kind,
                generation: capability.generation))
    }

    func attachSeatConsumer(_ seat: BitmeadowDesktopSeat) -> Bool {
        guard let seatEventBroker else { return false }
        seatEventBroker.attach(seat)
        return true
    }

    func detachSeatConsumer(_ seat: BitmeadowDesktopSeat) {
        seatEventBroker?.detach(seat)
    }
}

@MainActor
extension BitmeadowDesktopConnection: WpPresentationEvents {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    package func clockId(
        _ proxy: WaylandBorrowedProxy<WpPresentationClient>, clk_id: UInt32
    ) {
        presentationClockID = clk_id
    }
}

private final class BitmeadowDesktopSeatEventBroker: WlSeatEvents {
    private weak var consumer: BitmeadowDesktopSeat?
    private var capabilities: WlSeatCapability?

    init(proxy: WaylandProxy<WlSeatClient>)
        throws(WaylandProxyError)
    {
        try proxy.installListener(self)
    }

    func attach(_ consumer: BitmeadowDesktopSeat) {
        self.consumer = consumer
        if let capabilities {
            consumer.bindPointerIfNeeded(capabilities)
            consumer.bindKeyboardIfNeeded(capabilities)
            consumer.bindTouchIfNeeded(capabilities)
        }
    }

    func detach(_ expected: BitmeadowDesktopSeat? = nil) {
        guard expected == nil || consumer === expected else { return }
        consumer = nil
    }

    func capabilities(
        _ proxy: WaylandBorrowedProxy<WlSeatClient>,
        capabilities: WlSeatCapability
    ) {
        self.capabilities = capabilities
        consumer?.bindPointerIfNeeded(capabilities)
        consumer?.bindKeyboardIfNeeded(capabilities)
        consumer?.bindTouchIfNeeded(capabilities)
    }

    func name(
        _ proxy: WaylandBorrowedProxy<WlSeatClient>,
        name: String
    ) {}
}

extension BitmeadowDesktopOutput: WlOutputEvents {
    package func geometry(
        _ proxy: WaylandBorrowedProxy<WlOutputClient>,
        x: Int32,
        y: Int32,
        physical_width: Int32,
        physical_height: Int32,
        subpixel: WlOutputSubpixel,
        make: String,
        model: String,
        transform: WlOutputTransform
    ) {
        logicalX = x
        logicalY = y
    }

    package func mode(
        _ proxy: WaylandBorrowedProxy<WlOutputClient>,
        flags: WlOutputMode,
        width: Int32,
        height: Int32,
        refresh: Int32
    ) {
        guard flags.contains(.current) else { return }
        logicalWidth = width
        logicalHeight = height
        refreshMillihertz = max(0, refresh)
    }

    package func done(
        _ proxy: WaylandBorrowedProxy<WlOutputClient>
    ) {
        onChanged?()
    }

    package func scale(
        _ proxy: WaylandBorrowedProxy<WlOutputClient>,
        factor: Int32
    ) {
        self.scale = factor
    }

    package func name(
        _ proxy: WaylandBorrowedProxy<WlOutputClient>,
        name: String
    ) {
        self.name = name
    }

    package func description(
        _ proxy: WaylandBorrowedProxy<WlOutputClient>,
        description: String
    ) {}
}
#endif
