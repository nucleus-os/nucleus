import CompositorWindowManager
// Wire-level protocol behavior over the independent socketpair peer.
// Connection, input and shell cases extend this suite in separate files.

import Glibc
import LinuxPrimitives
import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Layers
import Renderer
import Testing
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch
import WaylandTestSupport

@testable import CompositorInput
@testable import CompositorWaylandRuntime

private let testDrmFormatXrgb8888: UInt32 = 0x3432_5258

@MainActor
func surface(
    in compositor: WlCompositor,
    withWireObjectID wireObjectID: UInt32
) -> WlSurface? {
    compositor.liveSurfaceIDs.lazy
        .compactMap { compositor.surface(id: $0) }
        .first {
            $0.protocolResource?.objectID == wireObjectID
        }
}

private final class AcceptingDmabufDelegate: DmabufDelegate {
    func dmabufSupportedFormats() -> [DmabufFormat] {
        [DmabufFormat(format: testDrmFormatXrgb8888, modifier: 0)]
    }
    func dmabufProbe(_: RenderDmabuf, answer _: @escaping @MainActor (Bool) -> Void) {}
    func dmabufReleased(_: RenderDmabuf) {}
    func dmabufReaders(surfaceObjectID _: UInt32?, current _: [UInt64]) -> [DmabufTranche] {
        [DmabufTranche(device: 0, formats: dmabufSupportedFormats())]
    }
    func dmabufScanoutTranche(outputID: UInt64) -> DmabufTranche? { nil }
}

/// A renderer with two outputs whose primary planes take different layouts.
private final class TwoOutputDmabufDelegate: DmabufDelegate {
    static let linearXRGB = DmabufFormat(format: testDrmFormatXrgb8888, modifier: 0)
    static let tiledXRGB = DmabufFormat(format: testDrmFormatXrgb8888, modifier: 0x10)
    static let linearARGB = DmabufFormat(format: 0x3432_5241, modifier: 0)

    var tranches: [UInt64: DmabufTranche] = [
        1: DmabufTranche(
            device: 0xA,
            // The plane also lists a layout the renderer does not sample.
            formats: [tiledXRGB, DmabufFormat(format: testDrmFormatXrgb8888, modifier: 0x999)]),
        2: DmabufTranche(device: 0xB, formats: [linearXRGB]),
    ]

    /// The GPUs that read each surface's buffers, by surface object id; the
    /// render device alone reads the rest.
    var readers: [UInt32: [DmabufTranche]] = [:]

    func dmabufSupportedFormats() -> [DmabufFormat] {
        [Self.linearXRGB, Self.tiledXRGB, Self.linearARGB]
    }
    func dmabufProbe(_: RenderDmabuf, answer _: @escaping @MainActor (Bool) -> Void) {}
    func dmabufReleased(_: RenderDmabuf) {}
    func dmabufReaders(surfaceObjectID: UInt32?, current _: [UInt64]) -> [DmabufTranche] {
        surfaceObjectID.flatMap { readers[$0] }
            ?? [DmabufTranche(device: 0x7, formats: dmabufSupportedFormats())]
    }
    func dmabufScanoutTranche(outputID: UInt64) -> DmabufTranche? { tranches[outputID] }
}

/// One decoded linux-dmabuf feedback tranche.
private struct FeedbackTranche: Equatable {
    var device: UInt64
    var indices: [UInt16]
    var flags: UInt32
}

/// The tranches of each complete feedback update `feedbackID` received, in
/// order: one array per `done`.
private func feedbackUpdates(_ events: [WireMessage], feedbackID: UInt32) -> [[FeedbackTranche]] {
    func array(_ message: WireMessage) -> [UInt8] {
        let count = Int(message.u32(0))
        return Array(message.body[4..<(4 + count)])
    }
    var updates: [[FeedbackTranche]] = []
    var tranches: [FeedbackTranche] = []
    var current = FeedbackTranche(device: 0, indices: [], flags: 0)
    for event in events where event.objectId == feedbackID {
        switch event.opcode {
        case 4:  // tranche_target_device
            current.device = array(event).enumerated().reduce(0) {
                $0 | UInt64($1.element) << (8 * UInt64($1.offset))
            }
        case 5:  // tranche_formats
            let bytes = array(event)
            current.indices = stride(from: 0, to: bytes.count, by: 2).map {
                UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8
            }
        case 6:  // tranche_flags
            current.flags = event.u32(0)
        case 3:  // tranche_done
            tranches.append(current)
            current = FeedbackTranche(device: 0, indices: [], flags: 0)
        case 0:  // done
            updates.append(tranches)
            tranches = []
        default:
            break
        }
    }
    return updates
}

@MainActor @Suite(.serialized)
struct WaylandProtocolConformanceTests {
    let graph = WaylandTestGraph()

    /// A decoded `wl_display.error` (object 1, opcode 0): offending object id, code, message.
    struct WireError {
        let objectID: UInt32
        let code: UInt32
        static func first(_ messages: [WireMessage]) -> WireError? {
            guard
                let m = WireMessage.first(
                    messages,
                    object: 1,
                    event: WlDisplayEventOpcode.error)
            else { return nil }
            return WireError(objectID: m.u32(0), code: m.u32(4))
        }
    }

    /// Bind a global discovered on the registry into `b` (registry is object 2).
    func bind(
        _ b: inout WireBuilder, _ iface: String, _ id: UInt32,
        _ globals: [(name: UInt32, interface: String, version: UInt32)]
    ) throws {
        guard let g = globals.first(where: { $0.interface == iface }) else {
            Issue.record("global \(iface) not advertised")
            throw CancellationError()
        }
        b.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
            $0.uint(g.name)
            $0.string(iface)
            $0.uint(g.version)
            $0.newId(id)
        }
    }

    // MARK: - registry contract

    /// The production router advertises only protocol versions whose requests and
    /// observable behavior Bitmeadow implements. This wire-visible contract prevents
    /// an inert protocol object from becoming discoverable accidentally.
    @Test func productionRegistryMatchesSupportedProtocolContract() throws {
        let graph = WaylandTestGraph()
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let client = try #require(WaylandTestClient(display: runtime.router.display))

        let actual = Dictionary(
            uniqueKeysWithValues: client.globals().map { ($0.interface, $0.version) })
        let expected: [String: UInt32] = [
            "wl_compositor": 7,
            "wl_fixes": 2,
            "wl_data_device_manager": 3,
            "wl_seat": 9,
            "wl_shm": 3,
            "wl_subcompositor": 1,
            "xdg_activation_v1": 1,
            "xdg_wm_base": 4,
            "zxdg_decoration_manager_v1": 2,
            "zxdg_exporter_v2": 1,
            "zxdg_importer_v2": 1,
            "zxdg_output_manager_v1": 3,
            "wp_cursor_shape_manager_v1": 1,
            "wp_alpha_modifier_v1": 1,
            "wp_color_manager_v1": UInt32(WpColorManagerV1Server.maximumVersion),
            "wp_color_representation_manager_v1": 1,
            "wp_commit_timing_manager_v1": 1,
            "wp_fifo_manager_v1": 1,
            "wp_fractional_scale_manager_v1": 1,
            "wp_linux_drm_syncobj_manager_v1": 1,
            "wp_presentation": 3,
            "wp_viewporter": 1,
            "ext_background_effect_manager_v1": 1,
            "ext_data_control_manager_v1": 1,
            "ext_idle_notifier_v1": 2,
            "ext_session_lock_manager_v1": 1,
            "ext_foreign_toplevel_list_v1": 1,
            "ext_foreign_toplevel_image_capture_source_manager_v1": 1,
            "ext_image_copy_capture_manager_v1": 1,
            "ext_output_image_capture_source_manager_v1": 1,
            "ext_workspace_manager_v1": 1,
            "org_kde_kwin_blur_manager": 1,
            "zwlr_foreign_toplevel_manager_v1": 3,
            "zwlr_gamma_control_manager_v1": 1,
            "zwlr_layer_shell_v1": 4,
            "zwlr_screencopy_manager_v1": 3,
            "zwp_idle_inhibit_manager_v1": 1,
            "zwp_input_method_manager_v2": 1,
            "zwp_keyboard_shortcuts_inhibit_manager_v1": 1,
            "zwp_linux_dmabuf_v1": 5,
            "zwp_pointer_constraints_v1": 1,
            "zwp_pointer_gestures_v1": 3,
            "zwp_relative_pointer_manager_v1": 1,
            "zwp_tablet_manager_v2": 2,
            "zwp_text_input_manager_v3": 2,
            "zwp_virtual_keyboard_manager_v1": 1,
            "wp_security_context_manager_v1": 1,
            "zwlr_output_manager_v1": 4,
        ]

        #expect(actual == expected)
        #expect(actual["wp_tearing_control_manager_v1"] == nil)
        // Xwayland's protocol is registered but filtered to the Xwayland client;
        // an ordinary client must never see it, or it could claim X11 windows.
        #expect(actual["xwayland_shell_v1"] == nil)
        #expect(actual["zwlr_virtual_pointer_manager_v1"] == nil)
    }

    enum KeymapTransition: CaseIterable { case unchanged, lockCycle, revoke }

    @Test(arguments: KeymapTransition.allCases)
    func pendingKeymapRequiresOriginalAuthority(_ transition: KeymapTransition) async throws {
        let author = WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() })
        let runtime = try #require(graph.routerRuntime(author: author))
        let keyboard = try #require(XkbKeyboard())
        graph.host.attach(input: InputDispatch(xkb: keyboard, graph: runtime))
        let trusted = try #require(
            WaylandTestClient(
                display: runtime.router.display,
                adoptServerEndpoint: { (endpoint: consuming WaylandOwnedFileDescriptor) in
                    graph.host.installTrustedSyntheticInputClient(fileDescriptor: endpoint.take())
                }))
        let globals = trusted.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_seat", 3, globals)
        try bind(&setup, "zwp_virtual_keyboard_manager_v1", 4, globals)
        setup.message(object: 4, opcode: 0) {
            $0.object(3)
            $0.newId(5)
        }
        try #require(trusted.send(setup))
        trusted.pump()
        guard let source = keyboard.duplicateKeymapDescriptor() else {
            Issue.record("missing keymap")
            return
        }
        let fd = source.withBorrowedDescriptor { dup($0.rawValue) }
        try #require(fd >= 0)
        keyboard.updateKey(evdevKeycode: 42, pressed: true)
        var request = WireBuilder()
        request.message(object: 5, opcode: 0) {
            $0.uint(1)
            $0.uint(keyboard.keymapSize)
        }
        try trusted.send(request, fds: OwnedTestFD(fd))
        trusted.pump(1)
        try #require(runtime.hasPendingStorage)
        switch transition {
        case .unchanged: break
        case .lockCycle:
            graph.model.sessionLockGate.begin()
            #expect(graph.model.sessionLockGate.end())
        case .revoke:
            graph.host.revokeTrustedSyntheticInputClient()
        }
        try await trusted.settleStorage()
        trusted.pump()
        #expect(!runtime.hasPendingStorage)
        // Installation creates fresh keyboard state. Stale work must leave
        // the original state intact even if the session is unlocked again.
        #expect(keyboard.pressedEvdevKeys().isEmpty == (transition == .unchanged))
        if transition == .lockCycle {
            let error = try #require(WireError.first(trusted.drainEvents()))
            #expect(error.objectID == 5)
            #expect(error.code == ZwpVirtualKeyboardV1Error.noKeymap.rawValue)
        }
    }

    /// Two virtual keyboards are two devices of one seat: a key both hold is
    /// pressed once, and is released only when the last lets go, here by
    /// going away.
    @Test func aKeyHeldOnTwoVirtualKeyboardsIsReleasedByTheLast() async throws {
        let author = WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() })
        let graph = WaylandTestGraph()
        let runtime = try #require(graph.routerRuntime(author: author))
        let keyboard = try #require(XkbKeyboard())
        graph.host.attach(input: InputDispatch(xkb: keyboard, graph: runtime))
        let trusted = try #require(
            WaylandTestClient(
                display: runtime.router.display,
                adoptServerEndpoint: { (endpoint: consuming WaylandOwnedFileDescriptor) in
                    graph.host.installTrustedSyntheticInputClient(fileDescriptor: endpoint.take())
                }))
        let globals = trusted.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_seat", 3, globals)
        try bind(&setup, "zwp_virtual_keyboard_manager_v1", 4, globals)
        for id: UInt32 in [5, 6] {
            setup.message(object: 4, opcode: 0) {
                $0.object(3)
                $0.newId(id)
            }
        }
        try #require(trusted.send(setup))
        trusted.pump()
        for id: UInt32 in [5, 6] {
            guard let source = keyboard.duplicateKeymapDescriptor() else {
                Issue.record("missing keymap")
                return
            }
            let fd = source.withBorrowedDescriptor { dup($0.rawValue) }
            try #require(fd >= 0)
            var keymap = WireBuilder()
            keymap.message(object: id, opcode: 0) {
                $0.uint(1)
                $0.uint(keyboard.keymapSize)
            }
            try trusted.send(keymap, fds: OwnedTestFD(fd))
            trusted.pump(1)
            try await trusted.settleStorage()
            trusted.pump()
        }

        let keyA: UInt32 = 30
        func send(_ build: (inout WireBuilder) -> Void) throws {
            var request = WireBuilder()
            build(&request)
            try #require(trusted.send(request))
            trusted.pump()
        }
        func press(_ id: UInt32, _ pressed: Bool) throws {
            try send {
                $0.message(object: id, opcode: 1) {
                    $0.uint(0)
                    $0.uint(keyA)
                    $0.uint(pressed ? 1 : 0)
                }
            }
        }
        try press(5, true)
        try press(6, true)
        #expect(keyboard.pressedEvdevKeys() == [keyA])
        try press(5, false)
        #expect(keyboard.pressedEvdevKeys() == [keyA])
        try press(5, true)
        try send { $0.message(object: 5, opcode: 3) { _ in } }
        #expect(keyboard.pressedEvdevKeys() == [keyA])
        try send { $0.message(object: 6, opcode: 3) { _ in } }
        #expect(keyboard.pressedEvdevKeys().isEmpty)
        #expect(WireError.first(trusted.drainEvents()) == nil)
    }

    @Test func theVirtualPointerIsVisibleOnlyOnTheSupervisorCapability() throws {
        let graph = WaylandTestGraph()
        let author = WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() })
        let runtime = try #require(graph.routerRuntime(author: author))
        let trusted = try #require(
            WaylandTestClient(
                display: runtime.router.display,
                adoptServerEndpoint: { (endpoint: consuming WaylandOwnedFileDescriptor) in
                    graph.host.installTrustedSyntheticInputClient(
                        fileDescriptor: endpoint.take())
                }))

        let globals = Dictionary(
            uniqueKeysWithValues: trusted.globals().map { ($0.interface, $0.version) })
        #expect(globals["zwp_virtual_keyboard_manager_v1"] == 1)
        #expect(globals["zwlr_virtual_pointer_manager_v1"] == 2)

        graph.host.revokeTrustedSyntheticInputClient()
        let ordinary = try #require(WaylandTestClient(display: runtime.router.display))
        let ordinaryNames = Set(ordinary.globals().map(\.interface))
        #expect(!ordinaryNames.contains("zwlr_virtual_pointer_manager_v1"))
    }

    // MARK: - core surface and XDG construction

    @Test func alphaModifierIsDoubleBufferedAndUniquePerSurface() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let client = try #require(
            WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let alphaManagerID: UInt32 = 4
        let surfaceID: UInt32 = 5
        let alphaSurfaceID: UInt32 = 6
        let multiplier = UInt32.max / 3

        var setup = WireBuilder()
        try bind(
            &setup, "wl_compositor", compositorID, globals)
        try bind(
            &setup, "wp_alpha_modifier_v1", alphaManagerID, globals)
        setup.request(
            object: compositorID,
            opcode: WlCompositorRequestOpcode.createSurface
        ) {
            $0.newId(surfaceID)
        }
        setup.request(
            object: alphaManagerID,
            opcode: WpAlphaModifierV1RequestOpcode.getSurface
        ) {
            $0.newId(alphaSurfaceID)
            $0.object(surfaceID)
        }
        setup.request(
            object: alphaSurfaceID,
            opcode: WpAlphaModifierSurfaceV1RequestOpcode.setMultiplier
        ) {
            $0.uint(multiplier)
        }
        #expect(client.send(setup))
        client.pump()

        let serverSurface = try #require(
            surface(
                in: runtime.compositor,
                withWireObjectID: surfaceID))
        #expect(serverSurface.aux.alphaMultiplier == UInt32.max)

        var commit = WireBuilder()
        commit.request(
            object: surfaceID,
            opcode: WlSurfaceRequestOpcode.commit
        ) { _ in }
        #expect(client.send(commit))
        client.pump()
        #expect(serverSurface.aux.alphaMultiplier == multiplier)

        var destroy = WireBuilder()
        destroy.request(
            object: alphaSurfaceID,
            opcode: WpAlphaModifierSurfaceV1RequestOpcode.destroy
        ) { _ in }
        #expect(client.send(destroy))
        client.pump()
        #expect(serverSurface.aux.alphaMultiplier == multiplier)

        #expect(client.send(commit))
        client.pump()
        #expect(serverSurface.aux.alphaMultiplier == UInt32.max)
    }

    @Test func alphaModifierRejectsASecondObjectForTheSameSurface() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let client = try #require(
            WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let alphaManagerID: UInt32 = 4
        let surfaceID: UInt32 = 5

        var request = WireBuilder()
        try bind(
            &request, "wl_compositor", compositorID, globals)
        try bind(
            &request, "wp_alpha_modifier_v1", alphaManagerID, globals)
        request.request(
            object: compositorID,
            opcode: WlCompositorRequestOpcode.createSurface
        ) {
            $0.newId(surfaceID)
        }
        request.request(
            object: alphaManagerID,
            opcode: WpAlphaModifierV1RequestOpcode.getSurface
        ) {
            $0.newId(6)
            $0.object(surfaceID)
        }
        request.request(
            object: alphaManagerID,
            opcode: WpAlphaModifierV1RequestOpcode.getSurface
        ) {
            $0.newId(7)
            $0.object(surfaceID)
        }
        #expect(client.send(request))
        client.pump()

        let error = try #require(
            WireError.first(client.drainEvents()))
        #expect(error.objectID == alphaManagerID)
        #expect(
            error.code
                == WpAlphaModifierV1Error.alreadyConstructed.rawValue)
    }

    private final class EffectsProbe: KdeBlurDelegate, BackgroundEffectDelegate {
        var region: RegionSnapshot?
        var whole = false
        var cleared = false
        var background: RegionSnapshot?

        func kdeBlurUpdated(_ surface: WlSurface, region: RegionSnapshot?, wholeSurface: Bool) {
            self.region = region
            whole = wholeSurface
        }

        func kdeBlurCleared(_ surface: WlSurface) { cleared = true }

        func backgroundBlurRegionUpdated(surfaceID: UInt32, region: RegionSnapshot?) {
            background = region
        }
    }

    // Exercise the server binding in isolation. The desktop does not advertise app menus.
    @Test func serverOnlyAppMenuDispatchPreservesBothAddressFields() throws {
        @MainActor
        final class Probe: OrgKdeKwinAppmenuRequests {
            var service: String?
            var path: String?

            func setAddress(
                _ request: WaylandRequest<OrgKdeKwinAppmenuServer>,
                service_name: String, object_path: String
            ) {
                service = service_name
                path = object_path
            }
        }
        let router = try #require(BitmeadowWaylandRouter())
        let probe = Probe()
        router.addGlobal(OrgKdeKwinAppmenuServer.global(implementation: probe))
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        var batch = WireBuilder()
        try bind(&batch, "org_kde_kwin_appmenu", 3, client.globals())
        batch.message(object: 3, opcode: 0) {
            $0.string("org.example.Application")
            $0.string("/MainMenu")
        }
        batch.message(object: 3, opcode: 1) { _ in }
        try #require(client.send(batch))
        client.pump()
        #expect(probe.service == "org.example.Application")
        #expect(probe.path == "/MainMenu")
    }

    @Test func blurProtocolsPublishAtTheirRespectiveCommitBoundaries() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let probe = EffectsProbe()
        let blur = OrgKdeKwinBlurManager()
        let effect = ExtBackgroundEffectManager()
        blur.delegate = probe
        effect.delegate = probe
        router.addGlobal(OrgKdeKwinBlurManagerServer.global(implementation: blur))
        router.addGlobal(
            ExtBackgroundEffectManagerV1Server.global(
                implementation: effect,
                installed: { manager, handle in
                    handle.sendCapabilities(
                        flags: ExtBackgroundEffectManagerV1Capability(
                            rawValue: manager.capabilities))
                }))
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var batch = WireBuilder()
        try bind(&batch, "wl_compositor", 3, globals)
        try bind(&batch, "org_kde_kwin_blur_manager", 4, globals)
        try bind(&batch, "ext_background_effect_manager_v1", 5, globals)
        batch.message(object: 3, opcode: 0) { $0.newId(6) }
        batch.message(object: 3, opcode: 1) { $0.newId(7) }
        batch.message(object: 7, opcode: 1) {
            $0.int(0)
            $0.int(0)
            $0.int(100)
            $0.int(50)
        }
        batch.message(object: 4, opcode: 0) {
            $0.newId(8)
            $0.object(6)
        }
        batch.message(object: 8, opcode: 1) { $0.object(7) }
        batch.message(object: 8, opcode: 0) { _ in }
        batch.message(object: 5, opcode: 1) {
            $0.newId(9)
            $0.object(6)
        }
        batch.message(object: 9, opcode: 1) { $0.object(7) }
        try #require(client.send(batch))
        client.pump()
        let capabilities = try #require(
            WireMessage.first(client.drainEvents(), object: 5, opcode: 0))
        #expect(capabilities.u32(0) == 1)
        #expect(probe.region?.rectangleCount == 1)
        #expect(!probe.whole)
        #expect(probe.background == nil)
        var commit = WireBuilder()
        commit.message(object: 4, opcode: 1) { $0.object(6) }
        commit.message(object: 6, opcode: 6) { _ in }
        try #require(client.send(commit))
        client.pump()
        #expect(probe.cleared)
        #expect(probe.background?.rectangleCount == 1)

        // The region goes with the object that set it, at the next commit.
        var destruction = WireBuilder()
        destruction.message(object: 9, opcode: 0) { _ in }
        try #require(client.send(destruction))
        client.pump()
        #expect(probe.background?.rectangleCount == 1)
        var last = WireBuilder()
        last.message(object: 6, opcode: 6) { _ in }
        try #require(client.send(last))
        client.pump()
        #expect(probe.background == nil)
    }

    @Test func parentCommitAppliesSynchronizedChildrenAndStacking() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let compositor = runtime.compositor
        let scene = RecordingSurfaceScene()
        compositor.sceneDelegate = scene
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var batch = WireBuilder()
        try bind(&batch, "wl_compositor", 3, globals)
        try bind(&batch, "wl_subcompositor", 4, globals)
        for id: UInt32 in [5, 6, 7] {
            batch.message(object: 3, opcode: 0) { $0.newId(id) }
        }
        for id: UInt32 in [6, 7] {
            batch.message(object: 4, opcode: 1) {
                $0.newId(id + 2)
                $0.object(id)
                $0.object(5)
            }
        }
        batch.message(object: 8, opcode: 1) {
            $0.int(10)
            $0.int(20)
        }
        batch.message(object: 9, opcode: 3) { $0.object(5) }
        batch.message(object: 6, opcode: 6) { _ in }
        try #require(client.send(batch))
        client.pump()
        #expect(scene.commits.isEmpty)
        let parent = try #require(surface(in: compositor, withWireObjectID: 5))
        let above = try #require(surface(in: compositor, withWireObjectID: 6))
        let below = try #require(surface(in: compositor, withWireObjectID: 7))
        var commit = WireBuilder()
        commit.message(object: 5, opcode: 6) { _ in }
        try #require(client.send(commit))
        client.pump()
        #expect(scene.commits.map(\.surfaceID) == [parent.id, above.id])
        #expect(parent.subsurfaceOrder == [below.objectId, parent.objectId, above.objectId])
        #expect(above.subsurfaceX == 10)
        #expect(above.subsurfaceY == 20)
    }

    @Test func fractionalScaleEventsAndViewportTransactions() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", 3, globals)
        try bind(&setup, "wp_viewporter", 4, globals)
        try bind(&setup, "wp_fractional_scale_manager_v1", 5, globals)
        setup.message(object: 3, opcode: 0) { $0.newId(6) }
        setup.message(object: 5, opcode: 1) {
            $0.newId(7)
            $0.object(6)
        }
        setup.message(object: 4, opcode: 1) {
            $0.newId(8)
            $0.object(6)
        }
        try #require(client.send(setup))
        client.pump()
        let target = try #require(surface(in: runtime.compositor, withWireObjectID: 6))
        target.setPreferredFractionalScale(180)
        target.setPreferredFractionalScale(180)
        target.setPreferredFractionalScale(240)
        let changes = client.drainEvents().filter { $0.objectId == 7 && $0.opcode == 0 }
        #expect(changes.map { $0.u32(0) } == [120, 180, 240])
        var pending = WireBuilder()
        pending.message(object: 8, opcode: 1) {
            $0.int(10 * 256)
            $0.int(20 * 256)
            $0.int(300 * 256)
            $0.int(200 * 256)
        }
        pending.message(object: 8, opcode: 2) {
            $0.int(1280)
            $0.int(720)
        }
        try #require(client.send(pending))
        client.pump()
        #expect(target.aux.viewportSource == nil)
        #expect(target.aux.viewportDestination == nil)
        var commit = WireBuilder()
        commit.message(object: 6, opcode: 6) { _ in }
        try #require(client.send(commit))
        client.pump()
        #expect(target.aux.viewportSource == WlFRect(x: 10, y: 20, width: 300, height: 200))
        #expect(target.aux.viewportDestination == WlSize(width: 1280, height: 720))
        var invalid = WireBuilder()
        invalid.message(object: 8, opcode: 1) {
            $0.int(-256)
            $0.int(0)
            $0.int(256)
            $0.int(256)
        }
        try #require(client.send(invalid))
        client.pump()
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.objectID == 8)
        #expect(error.code == 0)
    }

    @Test func stateOnlyChildCommitPreservesEarlierCachedBuffer() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let client = try #require(
            WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let subcompositorID: UInt32 = 4
        let shmID: UInt32 = 5
        let parentID: UInt32 = 6
        let childID: UInt32 = 7
        let subsurfaceID: UInt32 = 8
        let poolID: UInt32 = 9
        let bufferID: UInt32 = 10

        var request = WireBuilder()
        try bind(
            &request, "wl_compositor", compositorID, globals)
        try bind(
            &request, "wl_subcompositor", subcompositorID, globals)
        try bind(&request, "wl_shm", shmID, globals)
        request.request(
            object: compositorID,
            opcode: WlCompositorRequestOpcode.createSurface
        ) {
            $0.newId(parentID)
        }
        request.request(
            object: compositorID,
            opcode: WlCompositorRequestOpcode.createSurface
        ) {
            $0.newId(childID)
        }
        request.request(
            object: subcompositorID,
            opcode: WlSubcompositorRequestOpcode.getSubsurface
        ) {
            $0.newId(subsurfaceID)
            $0.object(childID)
            $0.object(parentID)
        }
        let fd = try appendShmBuffer(
            &request,
            shmId: shmID,
            poolId: poolID,
            bufId: bufferID,
            width: 16,
            height: 16,
            stride: 64,
            format: 0)
        request.request(
            object: childID,
            opcode: WlSurfaceRequestOpcode.attach
        ) {
            $0.object(bufferID)
            $0.int(0)
            $0.int(0)
        }
        request.request(
            object: childID,
            opcode: WlSurfaceRequestOpcode.commit
        ) { _ in }
        request.request(
            object: childID,
            opcode: WlSurfaceRequestOpcode.commit
        ) { _ in }
        request.request(
            object: parentID,
            opcode: WlSurfaceRequestOpcode.commit
        ) { _ in }
        try client.send(request, fds: fd)
        client.pump()

        let child = try #require(
            surface(
                in: runtime.compositor,
                withWireObjectID: childID))
        #expect(child.hasCurrentBuffer)
    }

    @Test func surfaceRejectsInvalidScaleAndTransform() throws {
        func run(
            opcode: WlSurfaceRequestOpcode,
            value: Int32,
            expectedCode: UInt32
        ) throws {
            let router = try #require(BitmeadowWaylandRouter())
            graph.compositor().register(in: router)
            let client = try #require(
                WaylandTestClient(display: router.display))
            let globals = client.globals()
            let compositorID: UInt32 = 3
            let surfaceID: UInt32 = 4
            var request = WireBuilder()
            try bind(
                &request, "wl_compositor", compositorID, globals)
            request.request(
                object: compositorID,
                opcode: WlCompositorRequestOpcode.createSurface
            ) {
                $0.newId(surfaceID)
            }
            request.request(object: surfaceID, opcode: opcode) {
                $0.int(value)
            }
            #expect(client.send(request))
            client.pump()
            let error = try #require(
                WireError.first(client.drainEvents()))
            #expect(error.objectID == surfaceID)
            #expect(error.code == expectedCode)
        }

        try run(opcode: .setBufferScale, value: 0, expectedCode: 0)
        try run(opcode: .setBufferTransform, value: 99, expectedCode: 1)
    }

    /// SDL attaches nothing and commits before it asks for an xdg_surface.
    /// Only a buffer, attached or committed, makes a surface unconstructible.
    @Test func xdgSurfaceIsConstructedAfterABufferlessCommitAndRefusedOverABuffer() throws {
        let compositorID: UInt32 = 3
        let wmBaseID: UInt32 = 4
        let shmID: UInt32 = 5
        let surfaceID: UInt32 = 6
        // A client names its new objects in order, so each half numbers its own.
        func session(
            _ router: BitmeadowWaylandRouter
        ) throws -> (WaylandTestClient, WireBuilder) {
            graph.compositor().register(in: router)
            XdgShell(display: router.display).register(in: router)
            let client = try #require(WaylandTestClient(display: router.display))
            let globals = client.globals()
            var request = WireBuilder()
            try bind(&request, "wl_compositor", compositorID, globals)
            try bind(&request, "xdg_wm_base", wmBaseID, globals)
            try bind(&request, "wl_shm", shmID, globals)
            request.request(
                object: compositorID, opcode: WlCompositorRequestOpcode.createSurface
            ) {
                $0.newId(surfaceID)
            }
            return (client, request)
        }
        func getXdgSurface(_ request: inout WireBuilder, as id: UInt32) {
            request.request(object: wmBaseID, opcode: XdgWmBaseRequestOpcode.getXdgSurface) {
                $0.newId(id)
                $0.object(surfaceID)
            }
        }
        let xdgSurfaceID: UInt32 = 7
        let toplevelID: UInt32 = 8

        let bufferless = try #require(BitmeadowWaylandRouter())
        var (client, request) = try session(bufferless)
        request.request(object: surfaceID, opcode: WlSurfaceRequestOpcode.attach) {
            $0.object(0)
            $0.int(0)
            $0.int(0)
        }
        request.request(object: surfaceID, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        getXdgSurface(&request, as: xdgSurfaceID)
        request.request(object: xdgSurfaceID, opcode: XdgSurfaceRequestOpcode.getToplevel) {
            $0.newId(toplevelID)
        }
        request.request(object: surfaceID, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        #expect(client.send(request))
        client.pump()
        let events = client.drainEvents()
        #expect(WireError.first(events) == nil)
        #expect(events.contains { $0.objectId == xdgSurfaceID && $0.opcode == 0 })

        let buffered = try #require(BitmeadowWaylandRouter())
        (client, request) = try session(buffered)
        let bufferID: UInt32 = 8
        let fd = try appendShmBuffer(
            &request, shmId: shmID, poolId: 7, bufId: bufferID,
            width: 16, height: 16, stride: 64, format: 0)
        request.request(object: surfaceID, opcode: WlSurfaceRequestOpcode.attach) {
            $0.object(bufferID)
            $0.int(0)
            $0.int(0)
        }
        getXdgSurface(&request, as: 9)
        try client.send(request, fds: fd)
        client.pump()
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.objectID == wmBaseID)
        #expect(error.code == 4)
    }

    /// Chrome hides a window by destroying its xdg objects and shows it again
    /// on the same wl_surface, which may only be a toplevel from then on.
    @Test func aSurfaceTakesItsRoleAgainAndNoOther() throws {
        let router = try #require(BitmeadowWaylandRouter())
        graph.compositor().register(in: router)
        XdgShell(display: router.display).register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let (compositorID, wmBaseID, surfaceID): (UInt32, UInt32, UInt32) = (3, 4, 5)
        var request = WireBuilder()
        try bind(&request, "wl_compositor", compositorID, globals)
        try bind(&request, "xdg_wm_base", wmBaseID, globals)
        request.request(object: compositorID, opcode: WlCompositorRequestOpcode.createSurface) {
            $0.newId(surfaceID)
        }
        func getXdgSurface(_ id: UInt32) {
            request.request(object: wmBaseID, opcode: XdgWmBaseRequestOpcode.getXdgSurface) {
                $0.newId(id)
                $0.object(surfaceID)
            }
        }
        for xdgSurface: UInt32 in [6, 8] {
            getXdgSurface(xdgSurface)
            request.request(object: xdgSurface, opcode: XdgSurfaceRequestOpcode.getToplevel) {
                $0.newId(xdgSurface + 1)
            }
            request.request(object: surfaceID, opcode: WlSurfaceRequestOpcode.commit) { _ in }
            #expect(client.send(request))
            client.pump()
            let events = client.drainEvents()
            #expect(WireError.first(events) == nil)
            #expect(events.contains { $0.objectId == xdgSurface && $0.opcode == 0 })
            request = WireBuilder()
            request.request(object: xdgSurface + 1, opcode: XdgToplevelRequestOpcode.destroy) {
                _ in
            }
            request.request(object: xdgSurface, opcode: XdgSurfaceRequestOpcode.destroy) { _ in }
        }

        let (positioner, popup): (UInt32, UInt32) = (10, 12)
        request.request(object: wmBaseID, opcode: XdgWmBaseRequestOpcode.createPositioner) {
            $0.newId(positioner)
        }
        request.request(object: positioner, opcode: XdgPositionerRequestOpcode.setSize) {
            $0.int(10)
            $0.int(10)
        }
        request.request(object: positioner, opcode: XdgPositionerRequestOpcode.setAnchorRect) {
            $0.int(0)
            $0.int(0)
            $0.int(10)
            $0.int(10)
        }
        getXdgSurface(11)
        request.request(object: 11, opcode: XdgSurfaceRequestOpcode.getPopup) {
            $0.newId(popup)
            $0.object(0)
            $0.object(positioner)
        }
        #expect(client.send(request))
        client.pump()
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.objectID == wmBaseID)
        #expect(error.code == 0)
    }

    @Test func xdgToplevelRejectsSelfParent() throws {
        let router = try #require(BitmeadowWaylandRouter())
        graph.compositor().register(in: router)
        XdgShell(display: router.display).register(in: router)
        let client = try #require(
            WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let wmBaseID: UInt32 = 4
        let surfaceID: UInt32 = 5
        let xdgSurfaceID: UInt32 = 6
        let toplevelID: UInt32 = 7

        var request = WireBuilder()
        try bind(
            &request, "wl_compositor", compositorID, globals)
        try bind(
            &request, "xdg_wm_base", wmBaseID, globals)
        request.request(
            object: compositorID,
            opcode: WlCompositorRequestOpcode.createSurface
        ) {
            $0.newId(surfaceID)
        }
        request.request(
            object: wmBaseID,
            opcode: XdgWmBaseRequestOpcode.getXdgSurface
        ) {
            $0.newId(xdgSurfaceID)
            $0.object(surfaceID)
        }
        request.request(
            object: xdgSurfaceID,
            opcode: XdgSurfaceRequestOpcode.getToplevel
        ) {
            $0.newId(toplevelID)
        }
        request.request(
            object: toplevelID,
            opcode: XdgToplevelRequestOpcode.setParent
        ) {
            $0.object(toplevelID)
        }
        #expect(client.send(request))
        client.pump()
        let error = try #require(
            WireError.first(client.drainEvents()))
        #expect(error.objectID == toplevelID)
        #expect(error.code == 1)
    }

    @Test func decorationModeIsBatchedIntoXdgConfigureCycle() throws {
        let router = try #require(BitmeadowWaylandRouter())
        graph.compositor().register(in: router)
        XdgShell(display: router.display).register(in: router)
        XdgDecorationManager().register(in: router)
        let client = try #require(
            WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let wmBaseID: UInt32 = 4
        let decorationManagerID: UInt32 = 5
        let surfaceID: UInt32 = 6
        let xdgSurfaceID: UInt32 = 7
        let toplevelID: UInt32 = 8
        let decorationID: UInt32 = 9

        var setup = WireBuilder()
        try bind(
            &setup, "wl_compositor", compositorID, globals)
        try bind(&setup, "xdg_wm_base", wmBaseID, globals)
        try bind(
            &setup, "zxdg_decoration_manager_v1",
            decorationManagerID, globals)
        setup.message(object: compositorID, opcode: 0) {
            $0.newId(surfaceID)
        }
        setup.message(object: wmBaseID, opcode: 2) {
            $0.newId(xdgSurfaceID)
            $0.object(surfaceID)
        }
        setup.message(object: xdgSurfaceID, opcode: 1) {
            $0.newId(toplevelID)
        }
        setup.message(object: decorationManagerID, opcode: 1) {
            $0.newId(decorationID)
            $0.object(toplevelID)
        }
        setup.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(setup))
        client.pump()
        let initial = client.drainEvents()
        #expect(
            WireMessage.first(
                initial, object: decorationID, opcode: 0)?.u32(0) == 2)

        var mode = WireBuilder()
        mode.message(object: decorationID, opcode: 1) {
            $0.uint(1)
        }
        #expect(client.send(mode))
        client.pump()
        let events = client.drainEvents()
        let decorationIndex = try #require(
            events.firstIndex {
                $0.objectId == decorationID && $0.opcode == 0
            })
        let toplevelIndex = try #require(
            events.firstIndex {
                $0.objectId == toplevelID && $0.opcode == 0
            })
        let surfaceIndex = try #require(
            events.firstIndex {
                $0.objectId == xdgSurfaceID && $0.opcode == 0
            })
        #expect(events[decorationIndex].u32(0) == 1)
        #expect(decorationIndex < toplevelIndex)
        #expect(toplevelIndex < surfaceIndex)
    }

    @Test func decorationRejectsDuplicateObjectAndInvalidMode() throws {
        func setupClient() throws -> (
            router: BitmeadowWaylandRouter,
            client: WaylandTestClient,
            managerID: UInt32,
            toplevelID: UInt32,
            decorationID: UInt32
        ) {
            let router = try #require(BitmeadowWaylandRouter())
            graph.compositor().register(in: router)
            XdgShell(display: router.display).register(in: router)
            XdgDecorationManager().register(in: router)
            let client = try #require(
                WaylandTestClient(display: router.display))
            let globals = client.globals()
            let compositorID: UInt32 = 3
            let wmBaseID: UInt32 = 4
            let managerID: UInt32 = 5
            let surfaceID: UInt32 = 6
            let xdgSurfaceID: UInt32 = 7
            let toplevelID: UInt32 = 8
            let decorationID: UInt32 = 9
            var setup = WireBuilder()
            try bind(
                &setup, "wl_compositor", compositorID, globals)
            try bind(&setup, "xdg_wm_base", wmBaseID, globals)
            try bind(
                &setup, "zxdg_decoration_manager_v1",
                managerID, globals)
            setup.message(object: compositorID, opcode: 0) {
                $0.newId(surfaceID)
            }
            setup.message(object: wmBaseID, opcode: 2) {
                $0.newId(xdgSurfaceID)
                $0.object(surfaceID)
            }
            setup.message(object: xdgSurfaceID, opcode: 1) {
                $0.newId(toplevelID)
            }
            setup.message(object: managerID, opcode: 1) {
                $0.newId(decorationID)
                $0.object(toplevelID)
            }
            #expect(client.send(setup))
            client.pump()
            _ = client.drainEvents()
            return (
                router, client, managerID, toplevelID,
                decorationID
            )
        }

        do {
            let context = try setupClient()
            var duplicate = WireBuilder()
            duplicate.message(
                object: context.managerID, opcode: 1
            ) {
                $0.newId(10)
                $0.object(context.toplevelID)
            }
            #expect(context.client.send(duplicate))
            context.client.pump()
            let error = try #require(
                WireError.first(context.client.drainEvents()))
            #expect(error.objectID == context.managerID)
            #expect(error.code == 1)
        }

        do {
            let context = try setupClient()
            var invalid = WireBuilder()
            invalid.message(
                object: context.decorationID, opcode: 1
            ) {
                $0.uint(99)
            }
            #expect(context.client.send(invalid))
            context.client.pump()
            let error = try #require(
                WireError.first(context.client.drainEvents()))
            #expect(error.objectID == context.decorationID)
            #expect(error.code == 0)
        }
    }

    @Test func dataDeviceDragNegotiatesAndFinishesOnTheWire() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        let seat = graph.seat(display: router.display)
        let dataDevice = WlDataDeviceManager(
            compositor: compositor,
            hitTester: RouterHitTester(
                server: graph.server, compositor: compositor,
                gate: graph.model.sessionLockGate),
            dataExchange: graph.server.dataExchange,
            display: router.display)
        compositor.register(in: router)
        seat.updateCapabilities(
            pointer: true, keyboard: false, touch: false)
        seat.register(in: router)
        dataDevice.register(in: router)

        let client = try #require(
            WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let seatID: UInt32 = 4
        let dataManagerID: UInt32 = 5
        let surfaceID: UInt32 = 6
        let pointerID: UInt32 = 7
        let sourceID: UInt32 = 8
        let deviceID: UInt32 = 9

        var setup = WireBuilder()
        try bind(
            &setup, "wl_compositor", compositorID, globals)
        try bind(&setup, "wl_seat", seatID, globals)
        try bind(
            &setup, "wl_data_device_manager", dataManagerID, globals)
        setup.message(object: compositorID, opcode: 0) {
            $0.newId(surfaceID)
        }
        setup.message(object: seatID, opcode: 0) {
            $0.newId(pointerID)
        }
        setup.message(object: dataManagerID, opcode: 0) {
            $0.newId(sourceID)
        }
        setup.message(object: dataManagerID, opcode: 1) {
            $0.newId(deviceID)
            $0.object(seatID)
        }
        setup.message(object: sourceID, opcode: 0) {
            $0.string("text/plain")
        }
        setup.message(object: sourceID, opcode: 2) {
            $0.uint(1 | 2)
        }
        #expect(client.send(setup))
        client.pump()
        _ = client.drainEvents()

        let surface = try #require(
            surface(
                in: compositor, withWireObjectID: surfaceID))
        let clientKey = try #require(surface.protocolResource?.clientID)
        _ = seat.pointerEnter(
            surface, surfaceX: 4, surfaceY: 5)
        let serial = seat.pointerButton(
            clientKey: clientKey,
            surface: surface,
            timeMsec: 10,
            button: 0x110,
            state: 1)
        #expect(serial != 0)
        router.flushClients()
        _ = client.drainEvents()

        var start = WireBuilder()
        start.message(object: deviceID, opcode: 0) {
            $0.object(sourceID)
            $0.object(surfaceID)
            $0.object(0)
            $0.uint(serial)
        }
        #expect(client.send(start))
        client.pump()
        #expect(dataDevice.dragActive)

        #expect(
            dataDevice.dragMotion(
                surfaceID: UInt64(surface.objectId),
                x: 12,
                y: 14,
                timeMsec: 11))
        router.flushClients()
        let entered = client.drainEvents()
        let offerEvent = try #require(
            WireMessage.first(
                entered, object: deviceID, opcode: 0))
        let offerID = offerEvent.u32(0)
        #expect(
            WireMessage.first(
                entered, object: offerID, opcode: 0) != nil)
        #expect(
            WireMessage.first(
                entered, object: offerID, opcode: 1) != nil)
        #expect(
            WireMessage.first(
                entered, object: deviceID, opcode: 1) != nil)
        #expect(
            WireMessage.first(
                entered, object: deviceID, opcode: 3) != nil)

        var accept = WireBuilder()
        accept.message(object: offerID, opcode: 0) {
            $0.uint(serial)
            $0.string("text/plain")
        }
        accept.message(object: offerID, opcode: 4) {
            $0.uint(1 | 2)
            $0.uint(2)
        }
        #expect(client.send(accept))
        client.pump()
        let negotiated = client.drainEvents()
        #expect(
            WireMessage.first(
                negotiated, object: sourceID, opcode: 0) != nil)
        #expect(
            WireMessage.first(
                negotiated, object: sourceID, opcode: 5) != nil)
        #expect(
            WireMessage.first(
                negotiated, object: offerID, opcode: 2) != nil)

        #expect(dataDevice.dropActiveDrag())
        router.flushClients()
        let dropped = client.drainEvents()
        #expect(
            WireMessage.first(
                dropped, object: deviceID, opcode: 4) != nil)
        #expect(
            WireMessage.first(
                dropped, object: sourceID, opcode: 3) != nil)

        // The drop ends the grab, though the receiver has yet to finish:
        // motion is the pointer's again and a second release drops nothing.
        #expect(!dataDevice.dragActive)
        #expect(!dataDevice.dragMotion(surfaceID: 0, x: 0, y: 0, timeMsec: 0))
        #expect(!dataDevice.dropActiveDrag())
        router.flushClients()
        #expect(WireMessage.first(client.drainEvents(), object: deviceID, opcode: 4) == nil)

        var finish = WireBuilder()
        finish.message(object: offerID, opcode: 3) { _ in }
        #expect(client.send(finish))
        client.pump()
        let finished = client.drainEvents()
        #expect(
            WireMessage.first(
                finished, object: sourceID, opcode: 4) != nil)
        #expect(!dataDevice.dragActive)
    }

    // MARK: - layer-shell

    /// A layer surface must reject an out-of-range anchor bitfield with invalid_anchor
    /// (value 2 on the layer_surface). Regression guard for the `set_anchor` validation.
    @Test func layerShellRejectsInvalidAnchor() throws {
        let router = try #require(BitmeadowWaylandRouter())
        graph.compositor().register(in: router)
        WlOutput(
            state: testOutput(
                physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 1920, pixelHeight: 1080,
                refreshMhz: 60000, name: "DP-1")
        ).register(in: router)
        let layerShell = ZwlrLayerShell(display: router.display)
        layerShell.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let lsId: UInt32 = 3
        let compId: UInt32 = 4
        let outId: UInt32 = 5
        let surfId: UInt32 = 6
        let layerId: UInt32 = 7

        var a = WireBuilder()
        try bind(&a, "zwlr_layer_shell_v1", lsId, globals)
        try bind(&a, "wl_compositor", compId, globals)
        try bind(&a, "wl_output", outId, globals)
        a.message(object: compId, opcode: 0) { $0.newId(surfId) }  // create_surface
        a.message(object: lsId, opcode: 0) {  // get_layer_surface(top=2, "panel")
            $0.newId(layerId)
            $0.object(surfId)
            $0.object(outId)
            $0.uint(2)
            $0.string("panel")
        }
        // set_anchor: bit outside top|bottom|left|right
        a.message(object: layerId, opcode: 1) { $0.uint(0x40) }
        client.send(a)
        client.pump()

        let err = try #require(WireError.first(client.drainEvents()), "expected a protocol error")
        #expect(err.objectID == layerId)
        #expect(err.code == 2)  // invalid_anchor
    }

    /// `set_layer` with an out-of-range layer must raise invalid_layer (value 1), not
    /// invalid_anchor. Regression guard for the corrected error code.
    @Test func layerShellRejectsInvalidLayer() throws {
        let router = try #require(BitmeadowWaylandRouter())
        graph.compositor().register(in: router)
        WlOutput(
            state: testOutput(
                physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 1920, pixelHeight: 1080,
                refreshMhz: 60000, name: "DP-1")
        ).register(in: router)
        ZwlrLayerShell(display: router.display).register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let lsId: UInt32 = 3
        let compId: UInt32 = 4
        let outId: UInt32 = 5
        let surfId: UInt32 = 6
        let layerId: UInt32 = 7

        var a = WireBuilder()
        try bind(&a, "zwlr_layer_shell_v1", lsId, globals)
        try bind(&a, "wl_compositor", compId, globals)
        try bind(&a, "wl_output", outId, globals)
        a.message(object: compId, opcode: 0) { $0.newId(surfId) }
        a.message(object: lsId, opcode: 0) {
            $0.newId(layerId)
            $0.object(surfId)
            $0.object(outId)
            $0.uint(2)
            $0.string("panel")
        }
        a.message(object: layerId, opcode: 8) { $0.uint(4) }  // set_layer: 4 is out of range (0…3)
        client.send(a)
        client.pump()

        let err = try #require(WireError.first(client.drainEvents()), "expected a protocol error")
        #expect(err.objectID == layerId)
        #expect(err.code == 1)  // invalid_layer, not 2 (invalid_anchor)
    }

    /// The initial buffer is not part of the layer-shell construction commit. A client
    /// must first receive and acknowledge configure; accepting the buffer early makes
    /// the compositor and client disagree about the role's arranged size.
    @Test func layerShellRejectsBufferBeforeAckConfigure() throws {
        let router = try #require(BitmeadowWaylandRouter())
        graph.compositor().register(in: router)
        WlOutput(
            state: testOutput(
                physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 1920, pixelHeight: 1080,
                refreshMhz: 60_000, name: "DP-1")
        ).register(in: router)
        ZwlrLayerShell(display: router.display).register(in: router)

        let client = try #require(
            WaylandTestClient(display: router.display))
        let globals = client.globals()
        let shmID: UInt32 = 3
        let compositorID: UInt32 = 4
        let outputID: UInt32 = 5
        let shellID: UInt32 = 6
        let surfaceID: UInt32 = 7
        let layerID: UInt32 = 8
        let poolID: UInt32 = 9
        let bufferID: UInt32 = 10

        var setup = WireBuilder()
        try bind(&setup, "wl_shm", shmID, globals)
        try bind(&setup, "wl_compositor", compositorID, globals)
        try bind(&setup, "wl_output", outputID, globals)
        try bind(&setup, "zwlr_layer_shell_v1", shellID, globals)
        setup.message(object: compositorID, opcode: 0) {
            $0.newId(surfaceID)
        }
        setup.message(object: shellID, opcode: 0) {
            $0.newId(layerID)
            $0.object(surfaceID)
            $0.object(outputID)
            $0.uint(2)
            $0.string("panel")
        }
        setup.message(object: layerID, opcode: 0) {
            $0.uint(4)
            $0.uint(4)
        }
        setup.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(setup))
        client.pump()
        let configured = client.drainEvents()
        #expect(
            WireMessage.first(
                configured, object: layerID, opcode: 0) != nil)

        var create = WireBuilder()
        let fd = try appendShmBuffer(
            &create,
            shmId: shmID, poolId: poolID, bufId: bufferID,
            width: 4, height: 4, stride: 16, format: 0)
        try client.send(create, fds: fd)
        client.pump()

        var map = WireBuilder()
        map.message(object: surfaceID, opcode: 1) {
            $0.object(bufferID)
            $0.int(0)
            $0.int(0)
        }
        map.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(map))
        client.pump()

        let error = try #require(
            WireError.first(client.drainEvents()))
        #expect(error.objectID == layerID)
        #expect(error.code == 0)
    }

    // MARK: - foreign-toplevel

    /// Decode a zwlr_foreign_toplevel_handle_v1.state event (opcode 4) — a wl_array of
    /// u32 state values (byte-length prefixed).
    private func stateSet(_ m: WireMessage) -> [UInt32] {
        let byteLen = Int(m.u32(0))
        var out: [UInt32] = []
        var off = 4
        while off + 4 <= 4 + byteLen {
            out.append(m.u32(off))
            off += 4
        }
        return out
    }

    /// The handle `state` array must carry `minimized` (value 1) exactly when the model
    /// window is minimized — in both directions. Regression guard for the state that was
    /// previously never reported (so taskbars rendered minimized windows as un-minimized),
    /// and the reconcile path the unminimize fix drives.
    @MainActor @Test func foreignToplevelReportsMinimizedState() throws {
        let graph = WaylandTestGraph()
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let server = graph.server

        let window = server.createWindow(source: .xdg)
        window.managedAppWindow = true
        window.surfaceObjectId = 4242
        window.title = "T"
        window.appId = "app"
        window.mapped = true
        window.minimized = true

        let manager = ZwlrForeignToplevelManager(compositor: compositor, server: server)
        manager.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let mgrId: UInt32 = 3

        var a = WireBuilder()
        // bind → replays the window
        try bind(&a, "zwlr_foreign_toplevel_manager_v1", mgrId, globals)
        client.send(a)
        client.pump()
        let enumerated = client.drainEvents()

        // The manager announces the handle (toplevel event, opcode 0, new_id arg).
        let toplevel = try #require(
            WireMessage.first(enumerated, object: mgrId, opcode: 0), "no toplevel handle")
        let handleId = toplevel.u32(0)
        // The replayed state array carries minimized.
        let firstState = try #require(
            enumerated.last { $0.objectId == handleId && $0.opcode == 4 }, "no state event")
        #expect(
            stateSet(firstState).contains(1),
            "minimized must be reported when the window is minimized")

        // Restore the window: the next reconcile drops minimized from the state array.
        window.minimized = false
        server.drainChanges()
        let afterRestore = client.drainEvents()
        let restoredState = try #require(
            afterRestore.last { $0.objectId == handleId && $0.opcode == 4 },
            "no state event after restore")
        #expect(
            !stateSet(restoredState).contains(1), "minimized must clear when the window is restored"
        )
    }

    // MARK: - screencopy

    private final class ScreencopyStub: ScreencopyDelegate {
        func screencopyConfiguration(
            output: WlOutput?, region: WlRect?
        ) -> ScreencopyConfiguration? {
            // Advertise a 64×48 XRGB8888 frame at stride 256.
            ScreencopyConfiguration(
                params: ScreencopyParams(
                    shmFormat: 1, width: 64, height: 48,
                    stride: 256, drmFourcc: 0x3432_5258),
                sourceRegion: nil)
        }
        func screencopyCapture(
            output: WlOutput?,
            configuration: ScreencopyConfiguration,
            overlayCursor: Bool,
            buffer: WaylandResourceReference<WlBufferServer>,
            withDamage: Bool,
            previous: OutputCaptureMark?,
            completion: @escaping @MainActor (ScreencopyResult) -> Void
        ) -> UInt64? {
            completion(
                ScreencopyResult(
                    ok: false, tvSecHi: 0, tvSecLo: 0,
                    tvNsec: 0, flags: 0))
            return 1
        }
        func screencopyCancelCapture(_: UInt64) {}
    }

    private final class SuccessfulScreencopyStub: ScreencopyDelegate {
        var captureCount = 0
        var cancelledRequestIDs: [UInt64] = []
        var pendingCompletion: (@MainActor (ScreencopyResult) -> Void)?
        var lastCompletion: (@MainActor (ScreencopyResult) -> Void)?

        func screencopyConfiguration(
            output: WlOutput?, region: WlRect?
        ) -> ScreencopyConfiguration? {
            guard region == nil else { return nil }
            return ScreencopyConfiguration(
                params: ScreencopyParams(
                    shmFormat: 1, width: 4, height: 4,
                    stride: 16, drmFourcc: testDrmFormatXrgb8888),
                sourceRegion: nil)
        }

        func screencopyCapture(
            output: WlOutput?,
            configuration: ScreencopyConfiguration,
            overlayCursor: Bool,
            buffer: WaylandResourceReference<WlBufferServer>,
            withDamage: Bool,
            previous: OutputCaptureMark?,
            completion: @escaping @MainActor (ScreencopyResult) -> Void
        ) -> UInt64? {
            captureCount += 1
            pendingCompletion = completion
            lastCompletion = completion
            return 88
        }
        func screencopyCancelCapture(_ requestID: UInt64) {
            cancelledRequestIDs.append(requestID)
            pendingCompletion = nil
        }

        func complete() {
            let completion = pendingCompletion
            pendingCompletion = nil
            completion?(success)
        }

        func repeatLastCompletion() {
            lastCompletion?(success)
        }

        private var success: ScreencopyResult {
            ScreencopyResult(
                ok: true, tvSecHi: 0, tvSecLo: 73,
                tvNsec: 19, flags: 1)
        }
    }

    /// A region's edges are the pixel boundaries nearest them at the output's
    /// exact scale, inside the output.
    @Test func screencopyRegionsAreTheNearestPixelsAtTheExactScale() throws {
        func project(_ origin: Int32, _ length: Int32, _ scale: Double, _ extent: UInt32)
            -> [Int32]?
        {
            RouterRenderDriver.projectCaptureAxis(
                origin: origin, length: length, scale: scale, pixelExtent: extent
            ).map { [$0.origin, $0.length] }
        }
        #expect(project(-10, 30, 2, 200) == [0, 40])
        #expect(project(100, 1, 2, 200) == nil)
        #expect(project(-5, 5, 2, 200) == nil)
        // 2560 pixels at 1.5 are 1707 whole points, the last one partial.
        #expect(project(0, 1707, 1.5, 2560) == [0, 2560])
        #expect(project(1001, 101, 1.5, 2560) == [1502, 151])
        #expect(project(1706, 1, 1.5, 2560) == [2559, 1])
        // Regions that share an edge share its boundary.
        #expect(project(11, 3, 1.25, 1000) == [14, 4])
        #expect(project(14, 3, 1.25, 1000) == [18, 3])
        // A point smaller than a pixel still has one.
        #expect(project(1, 1, 0.25, 1000) == [0, 1])
    }

    /// A copy asks the renderer for its output's next frame at once, and
    /// reports `ready` only when that copy finishes, with its time.
    @Test func screencopyCompletesWhenItsFrameCopyFinishes() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let outputID: UInt64 = 701
        let output = WlOutput(
            state: testOutput(
                id: outputID, physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 4,
                pixelHeight: 4, refreshMhz: 60_000, name: "DP-1"))
        #expect(output.register(in: router))
        let stub = SuccessfulScreencopyStub()
        let manager = ScreencopyManager()
        manager.delegate = stub
        manager.register(in: router)

        let client = try #require(
            WaylandTestClient(display: router.display))
        let globals = client.globals()
        let shmID: UInt32 = 3
        let outputObjectID: UInt32 = 4
        let managerID: UInt32 = 5
        let poolID: UInt32 = 6
        let bufferID: UInt32 = 7
        let frameID: UInt32 = 8

        var setup = WireBuilder()
        try bind(&setup, "wl_shm", shmID, globals)
        try bind(
            &setup, "wl_output", outputObjectID, globals)
        try bind(
            &setup, "zwlr_screencopy_manager_v1",
            managerID, globals)
        #expect(client.send(setup))
        client.pump()
        _ = client.drainEvents()

        var shm = WireBuilder()
        let fd = try appendShmBuffer(
            &shm, shmId: shmID, poolId: poolID,
            bufId: bufferID, width: 4, height: 4,
            stride: 16, format: 1)
        try client.send(shm, fds: fd)
        client.pump()
        _ = client.drainEvents()

        var capture = WireBuilder()
        capture.message(object: managerID, opcode: 0) {
            $0.newId(frameID)
            $0.int(0)
            $0.object(outputObjectID)
        }
        capture.message(object: frameID, opcode: 0) {
            $0.object(bufferID)
        }
        #expect(client.send(capture))
        client.pump()
        let beforeCopy = client.drainEvents()
        let params = try #require(WireMessage.first(beforeCopy, object: frameID, opcode: 0))
        #expect([0, 4, 8, 12].map { params.u32($0) } == [1, 4, 4, 16])
        let dma = try #require(WireMessage.first(beforeCopy, object: frameID, opcode: 5))
        #expect(dma.u32(0) == testDrmFormatXrgb8888)
        #expect(beforeCopy.last?.objectId == frameID)
        #expect(beforeCopy.last?.opcode == 6)
        #expect(
            WireMessage.first(
                beforeCopy, object: frameID,
                opcode: 2) == nil)
        #expect(stub.captureCount == 1)

        stub.complete()
        client.pump()
        let afterSubmission = client.drainEvents()
        let flags = try #require(WireMessage.first(afterSubmission, object: frameID, opcode: 1))
        #expect(flags.u32(0) == 1)
        let ready = try #require(
            WireMessage.first(
                afterSubmission, object: frameID, opcode: 2))
        #expect(ready.u32(0) == 0)
        #expect(ready.u32(4) == 73)
        #expect(ready.u32(8) == 19)
        #expect(stub.pendingCompletion == nil)
        stub.repeatLastCompletion()
        client.pump()
        #expect(client.drainEvents().isEmpty)

        // Destroying a frame after its GPU capture begins must cancel that exact
        // request and discard its completion before the retained wl_buffer dies.
        let cancelledFrameID: UInt32 = 9
        var cancelledCapture = WireBuilder()
        cancelledCapture.message(object: managerID, opcode: 0) {
            $0.newId(cancelledFrameID)
            $0.int(0)
            $0.object(outputObjectID)
        }
        cancelledCapture.message(object: cancelledFrameID, opcode: 0) {
            $0.object(bufferID)
        }
        #expect(client.send(cancelledCapture))
        client.pump()
        _ = client.drainEvents()
        #expect(stub.captureCount == 2)
        #expect(stub.pendingCompletion != nil)

        var destroyFrame = WireBuilder()
        destroyFrame.message(object: cancelledFrameID, opcode: 1) { _ in }
        #expect(client.send(destroyFrame))
        client.pump()
        #expect(stub.cancelledRequestIDs == [88])
        #expect(stub.pendingCompletion == nil)
        #expect(client.drainEvents().map(\.objectId) == [1])
        stub.repeatLastCompletion()
        client.pump()
        #expect(client.drainEvents().isEmpty)

        var unavailable = WireBuilder()
        unavailable.message(object: managerID, opcode: 1) {
            $0.newId(10)
            $0.int(0)
            $0.object(outputObjectID)
            $0.int(0)
            $0.int(0)
            $0.int(32)
            $0.int(32)
        }
        try #require(client.send(unavailable))
        client.pump()
        #expect(WireMessage.first(client.drainEvents(), object: 10, opcode: 3) != nil)

        var reuse = WireBuilder()
        reuse.message(object: frameID, opcode: 0) { $0.object(bufferID) }
        try #require(client.send(reuse))
        client.pump()
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.objectID == frameID)
        #expect(error.code == 0)
    }

    /// `copy` with a buffer whose format/size/stride doesn't match the advertised params
    /// must be rejected with invalid_buffer (value 1) before any readback. Regression
    /// guard for the validation that pre-empts an out-of-bounds copy.
    @Test func screencopyRejectsMismatchedBuffer() throws {
        let router = try #require(BitmeadowWaylandRouter())
        graph.compositor().register(in: router)
        WlOutput(
            state: testOutput(
                physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 64, pixelHeight: 48,
                refreshMhz: 60000, name: "DP-1")
        ).register(in: router)
        let stub = ScreencopyStub()
        let mgr = ScreencopyManager()
        mgr.delegate = stub
        mgr.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let shmId: UInt32 = 3
        let outId: UInt32 = 4
        let scId: UInt32 = 5
        let poolId: UInt32 = 6
        let bufId: UInt32 = 7
        let frameId: UInt32 = 8

        var bindings = WireBuilder()
        try bind(&bindings, "wl_shm", shmId, globals)
        try bind(&bindings, "wl_output", outId, globals)
        try bind(&bindings, "zwlr_screencopy_manager_v1", scId, globals)
        #expect(client.send(bindings))
        client.pump()

        // A 4×4/stride-16/ARGB buffer — mismatches the advertised 64×48/256/XRGB frame.
        var shm = WireBuilder()
        let fd = try appendShmBuffer(
            &shm, shmId: shmId, poolId: poolId, bufId: bufId,
            width: 4, height: 4, stride: 16, format: 0)
        try client.send(shm, fds: fd)
        client.pump()

        var capture = WireBuilder()
        capture.message(object: scId, opcode: 0) {
            $0.newId(frameId)
            $0.int(0)
            $0.object(outId)
        }
        #expect(client.send(capture))
        client.pump()
        // The frame advertises its buffer (opcode 0); the client then copies.
        #expect(
            WireMessage.first(client.drainEvents(), object: frameId, opcode: 0) != nil,
            "no buffer event")

        var b = WireBuilder()
        b.message(object: frameId, opcode: 0) { $0.object(bufId) }  // copy(buffer)
        client.send(b)
        client.pump()
        let err = try #require(WireError.first(client.drainEvents()), "expected invalid_buffer")
        #expect(err.objectID == frameId)
        #expect(err.code == 1)  // invalid_buffer
    }

    // MARK: - buffer helper

    /// A memfd-backed wl_shm pool with one buffer, appended to `b`. Returns the fd to
    /// pass to `client.send(_, fd:)` (SCM_RIGHTS). The owned wrapper closes it after send.
    /// `format` 0 = ARGB8888, 1 = XRGB8888.
    func appendShmBuffer(
        _ b: inout WireBuilder, shmId: UInt32, poolId: UInt32, bufId: UInt32,
        width: Int32, height: Int32, stride: Int32, format: UInt32
    ) throws -> OwnedTestFD {
        let (size, overflow) = stride.multipliedReportingOverflow(by: height)
        guard !overflow, size > 0 else { throw WaylandWireError.sizeOverflow }
        let fd = unsafe memfd_create("bitmeadow-wayland-conformance", 0)
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        let owned = OwnedTestFD(fd)
        guard ftruncate(fd, off_t(size)) == 0 else {
            throw WaylandWireError.systemCall("ftruncate", errno)
        }
        b.message(object: shmId, opcode: 0) {
            $0.newId(poolId)
            $0.int(size)
        }  // create_pool (fd ancillary)
        b.message(object: poolId, opcode: 0) {  // create_buffer
            $0.newId(bufId)
            $0.int(0)
            $0.int(width)
            $0.int(height)
            $0.int(stride)
            $0.uint(format)
        }
        return owned
    }

    // MARK: - dmabuf surface feedback

    @Test func dmaBufVersionsDeliverEquivalentLayoutsAndValidateImports() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let dmabuf = ZwpLinuxDmabuf()
        let delegate = TwoOutputDmabufDelegate()
        dmabuf.delegate = delegate
        dmabuf.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        let global = try #require(globals.first { $0.interface == "zwp_linux_dmabuf_v1" })
        var setup = WireBuilder()
        setup.message(object: 2, opcode: 0) {
            $0.uint(global.name)
            $0.string(global.interface)
            $0.uint(3)
            $0.newId(3)
        }
        try bind(&setup, global.interface, 4, globals)
        setup.message(object: 4, opcode: 2) { $0.newId(5) }
        try #require(client.send(setup))
        client.pump()
        let reply = try client.receiveEvents()
        let modifiers = reply.messages.filter { $0.objectId == 3 && $0.opcode == 1 }
        let formats = delegate.dmabufSupportedFormats()
        #expect(modifiers.map { $0.u32(0) } == formats.map(\.format))
        #expect(
            modifiers.map { (UInt64($0.u32(4)) << 32) | UInt64($0.u32(8)) }
                == formats.map(\.modifier))
        #expect(!reply.messages.contains { $0.objectId == 4 })
        let table = try #require(WireMessage.first(reply.messages, object: 5, opcode: 1))
        let device = try #require(WireMessage.first(reply.messages, object: 5, opcode: 2))
        #expect(device.u32(0) == 8)
        #expect(device.u32(4) == 7)
        #expect(device.u32(8) == 0)
        #expect(reply.messages.last?.objectId == 5)
        #expect(reply.messages.last?.opcode == 0)
        try #require(reply.rights.count == 1)
        var expected = WireBuilder()
        for format in formats {
            expected.uint(format.format)
            expected.uint(0)
            expected.uint(UInt32(truncatingIfNeeded: format.modifier))
            expected.uint(UInt32(format.modifier >> 32))
        }
        try #require(table.u32(0) == UInt32(expected.bytes.count))
        var bytes = [UInt8](repeating: 0, count: expected.bytes.count)
        let readCount = reply.rights[0].withDescriptor { fd in
            bytes.withUnsafeMutableBytes { unsafe pread(fd, $0.baseAddress, $0.count, 0) }
        }
        #expect(readCount == bytes.count)
        #expect(bytes == expected.bytes)

        let raw = unsafe memfd_create("dmabuf-layout", 0)
        try #require(raw >= 0)
        let plane = OwnedTestFD(raw)
        try #require(ftruncate(raw, 256) == 0)
        var invalid = WireBuilder()
        invalid.message(object: 4, opcode: 1) { $0.newId(6) }
        invalid.message(object: 6, opcode: 1) {
            $0.uint(0)
            $0.uint(0)
            $0.uint(64)
            $0.uint(0)
            $0.uint(0)
        }
        invalid.message(object: 6, opcode: 2) {
            $0.int(4)
            $0.int(4)
            $0.uint(0xDEAD_BEEF)
            $0.uint(0)
        }
        try client.send(invalid, fds: plane)
        client.pump()
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.objectID == 6)
        #expect(error.code == 4)
    }

    @Test func surfaceFeedbackOffersACandidateItsOutputsScanoutLayouts() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let dmabuf = ZwpLinuxDmabuf()
        let delegate = TwoOutputDmabufDelegate()
        dmabuf.delegate = delegate
        dmabuf.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let dmabufID: UInt32 = 4
        let surfaceID: UInt32 = 5
        let surfaceFeedbackID: UInt32 = 6
        let defaultFeedbackID: UInt32 = 7
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", compositorID, globals)
        try bind(&setup, "zwp_linux_dmabuf_v1", dmabufID, globals)
        setup.message(object: compositorID, opcode: 0) { $0.newId(surfaceID) }
        setup.message(object: dmabufID, opcode: 3) {  // get_surface_feedback
            $0.newId(surfaceFeedbackID)
            $0.object(surfaceID)
        }
        #expect(client.send(setup))
        client.pump()
        let render = FeedbackTranche(device: 0x7, indices: [0, 1, 2], flags: 0)
        // Not a candidate yet: the render tranche alone.
        #expect(
            feedbackUpdates(client.drainEvents(), feedbackID: surfaceFeedbackID) == [[render]])

        let candidate = try #require(surface(in: compositor, withWireObjectID: surfaceID))
        func refresh(_ candidates: [UInt32: UInt64]) -> [[FeedbackTranche]] {
            dmabuf.refreshFeedback(scanoutCandidates: candidates)
            client.pump()
            return feedbackUpdates(client.drainEvents(), feedbackID: surfaceFeedbackID)
        }

        // A candidate on output 1 is offered the plane's layouts the renderer
        // samples, flagged scanout, ahead of the render tranche.
        let onOutput1 = FeedbackTranche(device: 0xA, indices: [1], flags: 1)
        #expect(refresh([candidate.objectId: 1]) == [[onOutput1, render]])
        // Nothing changed, so nothing is resent.
        #expect(refresh([candidate.objectId: 1]) == [])
        // Moving to an output whose plane takes other layouts resends.
        #expect(
            refresh([candidate.objectId: 2])
                == [[FeedbackTranche(device: 0xB, indices: [0], flags: 1), render]])
        // The plane's layouts changing resends.
        delegate.tranches[2] = DmabufTranche(
            device: 0xB, formats: [TwoOutputDmabufDelegate.linearARGB])
        #expect(
            refresh([candidate.objectId: 2])
                == [[FeedbackTranche(device: 0xB, indices: [2], flags: 1), render]])
        // A surface that stops being a candidate loses the scanout tranche.
        #expect(refresh([:]) == [[render]])

        // Default feedback never carries a scanout tranche.
        dmabuf.refreshFeedback(scanoutCandidates: [candidate.objectId: 1])
        var defaultFeedback = WireBuilder()
        defaultFeedback.message(object: dmabufID, opcode: 2) { $0.newId(defaultFeedbackID) }
        #expect(client.send(defaultFeedback))
        client.pump()
        let events = client.drainEvents()
        #expect(feedbackUpdates(events, feedbackID: defaultFeedbackID) == [[render]])
        #expect(feedbackUpdates(events, feedbackID: surfaceFeedbackID) == [[onOutput1, render]])
    }

    /// Two GPUs, each with a tiled layout of its own and one linear layout
    /// both sample. A surface's feedback names the GPU that shows it, offers
    /// a surface both show the layouts both sample first, and is resent once
    /// for each change.
    @Test func surfaceFeedbackNamesTheGPUsThatShowItsSurface() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let dmabuf = ZwpLinuxDmabuf()
        let delegate = TwoOutputDmabufDelegate()
        dmabuf.delegate = delegate
        dmabuf.register(in: router)

        let linear = DmabufFormat(format: testDrmFormatXrgb8888, modifier: 0)
        let firstTiled = DmabufFormat(format: testDrmFormatXrgb8888, modifier: 0x10)
        let secondTiled = DmabufFormat(format: testDrmFormatXrgb8888, modifier: 0x20)
        let first = DmabufTranche(device: 0xA0, formats: [firstTiled, linear])
        let second = DmabufTranche(device: 0xB0, formats: [secondTiled, linear])

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let dmabufID: UInt32 = 4
        let surfaceID: UInt32 = 5
        let feedbackID: UInt32 = 6
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", compositorID, globals)
        try bind(&setup, "zwp_linux_dmabuf_v1", dmabufID, globals)
        setup.message(object: compositorID, opcode: 0) { $0.newId(surfaceID) }
        #expect(client.send(setup))
        client.pump()
        let surface = try #require(surface(in: compositor, withWireObjectID: surfaceID))

        // The first update names the GPU that shows the surface.
        delegate.readers[surface.objectId] = [first]
        var request = WireBuilder()
        request.message(object: dmabufID, opcode: 3) {  // get_surface_feedback
            $0.newId(feedbackID)
            $0.object(surfaceID)
        }
        #expect(client.send(request))
        client.pump()
        let onFirst = [FeedbackTranche(device: 0xA0, indices: [0, 1], flags: 0)]
        #expect(feedbackUpdates(client.drainEvents(), feedbackID: feedbackID) == [onFirst])

        func refresh(_ readers: [DmabufTranche]) -> [[FeedbackTranche]] {
            delegate.readers[surface.objectId] = readers
            dmabuf.refreshFeedback(scanoutCandidates: [:])
            client.pump()
            return feedbackUpdates(client.drainEvents(), feedbackID: feedbackID)
        }
        #expect(refresh([first]) == [])
        // Shown by both, the surface is offered the layout both sample first,
        // then every layout of the GPU that shows most of it.
        let spanning = [
            FeedbackTranche(device: 0xA0, indices: [1], flags: 0),
            FeedbackTranche(device: 0xA0, indices: [0, 1], flags: 0),
        ]
        #expect(refresh([first, second]) == [spanning])
        #expect(refresh([first, second]) == [])
        // On the second GPU's output alone, it allocates for that GPU.
        let onSecond = [FeedbackTranche(device: 0xB0, indices: [0, 1], flags: 0)]
        #expect(refresh([second]) == [onSecond])
        #expect(refresh([second]) == [])
        // GPUs that share no layout offer no shared tranche.
        let apart = DmabufTranche(
            device: 0xC0, formats: [DmabufFormat(format: testDrmFormatXrgb8888, modifier: 0x30)])
        #expect(refresh([second, apart]) == [])
    }

    // MARK: - explicit synchronization

    @Test func syncobjPointsLatchDestroyAndRejectConflicts() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)

        let dmabuf = ZwpLinuxDmabuf()
        let dmabufDelegate = AcceptingDmabufDelegate()
        dmabuf.delegate = dmabufDelegate
        dmabuf.register(in: router)

        let synchronization = ClientSynchronizationSpy()
        let syncobj = WpLinuxDrmSyncobjManager { synchronization }
        syncobj.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let dmabufID: UInt32 = 4
        let syncobjManagerID: UInt32 = 5
        let surfaceID: UInt32 = 6
        let paramsID: UInt32 = 7
        let bufferID: UInt32 = 8
        let firstTimelineID: UInt32 = 9
        let syncobjSurfaceID: UInt32 = 10
        let secondTimelineID: UInt32 = 11

        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", compositorID, globals)
        try bind(&setup, "zwp_linux_dmabuf_v1", dmabufID, globals)
        try bind(&setup, "wp_linux_drm_syncobj_manager_v1", syncobjManagerID, globals)
        setup.message(object: compositorID, opcode: 0) { $0.newId(surfaceID) }
        #expect(client.send(setup))
        client.pump()
        _ = client.drainEvents()

        let dmabufFDValue = unsafe memfd_create("bitmeadow-syncobj-dmabuf", 0)
        try #require(dmabufFDValue >= 0)
        // Four rows at a 64-byte stride: the buffer the plane describes.
        try #require(ftruncate(dmabufFDValue, 256) == 0)
        let dmabufFD = OwnedTestFD(dmabufFDValue)
        var createBuffer = WireBuilder()
        createBuffer.message(object: dmabufID, opcode: 1) { $0.newId(paramsID) }
        createBuffer.message(object: paramsID, opcode: 1) {
            $0.uint(0)
            $0.uint(0)
            $0.uint(64)
            $0.uint(0)
            $0.uint(0)
        }
        createBuffer.message(object: paramsID, opcode: 3) {
            $0.newId(bufferID)
            $0.int(4)
            $0.int(4)
            $0.uint(testDrmFormatXrgb8888)
            $0.uint(0)
        }
        try client.send(createBuffer, fds: dmabufFD)
        client.pump()
        _ = client.drainEvents()

        func importTimeline(_ id: UInt32) throws {
            let value = unsafe memfd_create("bitmeadow-syncobj-timeline", 0)
            try #require(value >= 0)
            let fd = OwnedTestFD(value)
            var request = WireBuilder()
            request.message(object: syncobjManagerID, opcode: 2) { $0.newId(id) }
            try client.send(request, fds: fd)
            client.pump()
            _ = client.drainEvents()
        }

        try importTimeline(firstTimelineID)
        let firstTimeline = try #require(synchronization.forgetImported().first)
        var createSyncobjSurface = WireBuilder()
        createSyncobjSurface.message(object: syncobjManagerID, opcode: 1) {
            $0.newId(syncobjSurfaceID)
            $0.object(surfaceID)
        }
        #expect(client.send(createSyncobjSurface))
        client.pump()
        _ = client.drainEvents()

        var firstCommit = WireBuilder()
        firstCommit.message(object: surfaceID, opcode: 1) {
            $0.object(bufferID)
            $0.int(0)
            $0.int(0)
        }
        firstCommit.message(object: syncobjSurfaceID, opcode: 1) {
            $0.object(firstTimelineID)
            $0.uint(0)
            $0.uint(5)
        }
        firstCommit.message(object: syncobjSurfaceID, opcode: 2) {
            $0.object(firstTimelineID)
            $0.uint(0)
            $0.uint(10)
        }
        firstCommit.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(firstCommit))
        client.pump()
        #expect(WireError.first(client.drainEvents()) == nil)

        let surface = try #require(
            surface(
                in: compositor, withWireObjectID: surfaceID))
        let acquire = try #require(surface.aux.syncAcquire)
        let release = try #require(surface.aux.syncRelease)
        #expect(ObjectIdentifier(acquire.timeline) == firstTimeline && acquire.point == 5)
        #expect(ObjectIdentifier(release.timeline) == firstTimeline && release.point == 10)

        // The committed points still need the timeline the client destroys:
        // it lives until they are done with it.
        var destroyFirstTimeline = WireBuilder()
        destroyFirstTimeline.message(object: firstTimelineID, opcode: 0) { _ in }
        #expect(client.send(destroyFirstTimeline))
        client.pump()
        #expect(synchronization.released.isEmpty)

        let attachment = try #require(surface.takeBufferUse())
        let timeline = try #require(release.timeline as? ClientSynchronizationSpy.Timeline)
        #expect(timeline.signaled.isEmpty)
        attachment.finish()
        attachment.finish()
        #expect(timeline.signaled == [10])

        try importTimeline(secondTimelineID)
        var conflictingCommit = WireBuilder()
        conflictingCommit.message(object: surfaceID, opcode: 1) {
            $0.object(bufferID)
            $0.int(0)
            $0.int(0)
        }
        conflictingCommit.message(object: syncobjSurfaceID, opcode: 1) {
            $0.object(secondTimelineID)
            $0.uint(0)
            $0.uint(10)
        }
        conflictingCommit.message(object: syncobjSurfaceID, opcode: 2) {
            $0.object(secondTimelineID)
            $0.uint(0)
            $0.uint(5)
        }
        conflictingCommit.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(conflictingCommit))
        client.pump()
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.objectID == syncobjSurfaceID)
        #expect(error.code == 6)
    }

    @Test func aCommitWaitsUntilItsBufferFinishesRendering() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let synchronization = ClientSynchronizationSpy()
        // The buffer's rendering finishes when the pipe turns readable.
        var rendering: [Int32] = [-1, -1]
        #expect(unsafe pipe(&rendering) == 0)
        defer { rendering.forEach { _ = close($0) } }
        synchronization.dmabufReadiness = rendering[0]
        let compositor = graph.compositor()
        compositor.register(in: router)
        let dmabuf = ZwpLinuxDmabuf()
        let dmabufDelegate = AcceptingDmabufDelegate()
        dmabuf.delegate = dmabufDelegate
        dmabuf.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let dmabufID: UInt32 = 4
        let surfaceID: UInt32 = 5
        let paramsID: UInt32 = 6
        let bufferID: UInt32 = 7
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", compositorID, globals)
        try bind(&setup, "zwp_linux_dmabuf_v1", dmabufID, globals)
        setup.message(object: compositorID, opcode: 0) { $0.newId(surfaceID) }
        #expect(client.send(setup))
        client.pump()
        _ = client.drainEvents()

        let dmabufFDValue = unsafe memfd_create("bitmeadow-readiness-dmabuf", 0)
        try #require(dmabufFDValue >= 0)
        try #require(ftruncate(dmabufFDValue, 256) == 0)
        let dmabufFD = OwnedTestFD(dmabufFDValue)
        var createBuffer = WireBuilder()
        createBuffer.message(object: dmabufID, opcode: 1) { $0.newId(paramsID) }
        createBuffer.message(object: paramsID, opcode: 1) {
            $0.uint(0)
            $0.uint(0)
            $0.uint(64)
            $0.uint(0)
            $0.uint(0)
        }
        createBuffer.message(object: paramsID, opcode: 3) {
            $0.newId(bufferID)
            $0.int(4)
            $0.int(4)
            $0.uint(testDrmFormatXrgb8888)
            $0.uint(0)
        }
        try client.send(createBuffer, fds: dmabufFD)
        client.pump()
        _ = client.drainEvents()

        var mode = WireDisplayMode()
        mode.pixelWidth = 640
        mode.pixelHeight = 480
        mode.refreshMhz = 60_000
        graph.server.layout.time = DesktopTimeSource(steppedFrom: 1_000_000_000)
        graph.server.applyDisplay(OutputState(id: 1, name: "Test", mode: mode), primary: true)
        let display = try #require(graph.server.layout.display(id: 1))
        graph.server.clientSynchronization = synchronization
        var commit = WireBuilder()
        commit.message(object: surfaceID, opcode: 1) {
            $0.object(bufferID)
            $0.int(0)
            $0.int(0)
        }
        commit.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(commit))
        client.pump()
        #expect(WireError.first(client.drainEvents()) == nil)
        // Its fences were asked to signal by the frame it is committed to:
        // the next latch of the output it will show on.
        let deadline = try #require(synchronization.readinessDeadlines.first)
        #expect(synchronization.readinessDeadlines.count == 1)
        #expect(deadline == display.nextLatchNs)
        #expect(deadline >= graph.server.layout.now())

        let surface = try #require(surface(in: compositor, withWireObjectID: surfaceID))
        // Still rendering: the update waits, and the loop watches for it.
        #expect(surface.contentQueue.count == 1)
        #expect(compositor.bufferReadinessDescriptors.count == 1)
        compositor.serviceContentUpdates(nowNs: 0)
        #expect(surface.contentQueue.count == 1)

        // The rendering finishes after the turn's servicing, while the loop
        // arms its latches and chooses what to sleep on: it still wakes on
        // the buffer, however often it looks, until servicing applies it.
        var done: UInt8 = 1
        #expect(unsafe write(rendering[1], &done, 1) == 1)
        compositor.armLatches()
        #expect(compositor.nextContentDeadlineNs == nil)
        #expect(compositor.bufferReadinessDescriptors.count == 1)
        #expect(compositor.bufferReadinessDescriptors.count == 1)
        #expect(surface.contentQueue.count == 1)
        compositor.serviceContentUpdates(nowNs: 0)
        #expect(surface.contentQueue.isEmpty)
        #expect(compositor.bufferReadinessDescriptors.isEmpty)
    }

    private final class RecordingSurfaceScene: SurfaceSceneDelegate {
        var commits: [SurfaceCommit] = []
        var destroyedSurfaceIDs: [UInt32] = []

        func surfaceCommitted(_ commit: SurfaceCommit) {
            commits.append(commit)
        }

        func surfaceDestroyed(surfaceID: WlSurfaceID, clientSurfaceID: UInt32) {
            destroyedSurfaceIDs.append(surfaceID.rawValue)
        }

        func surfaceOutputsChanged(_ surface: WlSurface) {}
        func surfaceChildrenMoved(_ surface: WlSurface) {}
    }

    @Test func fragmentedRegionFailsOnlyItsOwnConnection() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        let healthy = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy(); healthy.destroy() }
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", 3, client.globals())
        setup.message(object: 3, opcode: 1) { $0.newId(4) }
        try #require(client.send(setup))
        client.pump()
        for start in stride(from: 0, to: WlRegion.fragmentLimit, by: 32) {
            var batch = WireBuilder()
            for i in start..<min(start + 32, WlRegion.fragmentLimit) {
                batch.message(object: 4, opcode: 1) {
                    $0.int(Int32(2 * i))
                    $0.int(0)
                    $0.int(1)
                    $0.int(1)
                }
            }
            try #require(client.send(batch))
            client.pump()
            #expect(WireError.first(client.drainEvents()) == nil)
        }
        var excess = WireBuilder()
        excess.message(object: 4, opcode: 1) {
            $0.int(0)
            $0.int(2)
            $0.int(1)
            $0.int(1)
        }
        try #require(client.send(excess))
        client.pump()
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.code == 2)
        #expect(!healthy.globals().isEmpty)
    }

    @Test func committedSurfaceSnapshotsRegionsAndClearsNullableState() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        let scene = RecordingSurfaceScene()
        compositor.sceneDelegate = scene
        compositor.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        var batch = WireBuilder()
        try bind(&batch, "wl_compositor", 3, client.globals())
        batch.message(object: 3, opcode: 0) { $0.newId(4) }
        batch.message(object: 3, opcode: 1) { $0.newId(5) }
        batch.message(object: 5, opcode: 1) {
            $0.int(0)
            $0.int(0)
            $0.int(100)
            $0.int(50)
        }
        for opcode: UInt16 in [4, 5] {
            batch.message(object: 4, opcode: opcode) { $0.object(5) }
        }
        batch.message(object: 5, opcode: 0) { _ in }  // region.destroy
        batch.message(object: 4, opcode: 8) { $0.int(2) }
        batch.message(object: 4, opcode: 2) {
            $0.int(0)
            $0.int(0)
            $0.int(640)
            $0.int(480)
        }
        batch.message(object: 4, opcode: 6) { _ in }
        for opcode: UInt16 in [4, 5] {
            batch.message(object: 4, opcode: opcode) { $0.object(0) }
        }
        batch.message(object: 4, opcode: 6) { _ in }
        try #require(client.send(batch))
        client.pump()
        try #require(scene.commits.count == 2)
        let initial = scene.commits[0]
        #expect(initial.isInitialCommit)
        #expect(initial.bufferScale == 2)
        #expect(initial.surfaceDamage == [WlRect(x: 0, y: 0, width: 640, height: 480)])
        #expect(initial.opaqueRegion?.rectangleCount == 1)
        #expect(initial.inputRegion?.rectangleCount == 1)
        let cleared = scene.commits[1]
        #expect(!cleared.isInitialCommit)
        #expect(cleared.bufferScale == 2)
        #expect(cleared.surfaceDamage.isEmpty)
        #expect(cleared.opaqueRegion == nil)
        #expect(cleared.inputRegion == nil)
    }

    @Test func sharedPoolBuffersOutlivePoolAndReleaseAfterSnapshot() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_shm", 3, globals)
        try bind(&setup, "wl_compositor", 4, globals)
        let fd = unsafe memfd_create("shared-pool", 0)
        try #require(fd >= 0)
        let owned = OwnedTestFD(fd)
        try #require(ftruncate(fd, 128) == 0)
        setup.message(object: 3, opcode: 0) {
            $0.newId(5)
            $0.int(128)
        }
        for id: UInt32 in [6, 7] {
            setup.message(object: 5, opcode: 0) {
                $0.newId(id)
                $0.int(id == 6 ? 0 : 64)
                $0.int(4)
                $0.int(4)
                $0.int(16)
                $0.uint(0)
            }
        }
        setup.message(object: 5, opcode: 1) { _ in }  // pool.destroy
        setup.message(object: 4, opcode: 0) { $0.newId(8) }
        try client.send(setup, fds: owned)
        client.pump()
        #expect(WireError.first(client.drainEvents()) == nil)
        for id: UInt32 in [6, 7, 0] {
            var update = WireBuilder()
            update.message(object: 8, opcode: 1) {
                $0.object(id)
                $0.int(0)
                $0.int(0)
            }
            update.message(object: 8, opcode: 6) { _ in }
            try #require(client.send(update))
            client.pump()
            let events = client.drainEvents()
            #expect(WireError.first(events) == nil)
            let releases = events.filter { [6, 7].contains($0.objectId) && $0.opcode == 0 }
            let expected: [UInt32] = id == 0 ? [] : [id]
            #expect(releases.map(\.objectId) == expected)
        }
    }

    @Test func destructionDiscardsUnpresentedFeedback() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        WpPresentation().register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var batch = WireBuilder()
        try bind(&batch, "wl_compositor", 3, globals)
        try bind(&batch, "wp_presentation", 4, globals)
        batch.message(object: 3, opcode: 0) { $0.newId(5) }
        batch.message(object: 4, opcode: 1) {
            $0.object(5)
            $0.newId(6)
        }
        batch.message(object: 5, opcode: 6) { _ in }
        batch.message(object: 5, opcode: 0) { _ in }
        try #require(client.send(batch))
        client.pump()
        let events = client.drainEvents()
        let clock = try #require(WireMessage.first(events, object: 4, opcode: 0))
        #expect(clock.u32(0) == UInt32(CLOCK_MONOTONIC))
        #expect(events.filter { $0.objectId == 6 }.map(\.opcode) == [2])
    }

    /// State-only commits retain the last attached buffer's geometry but must not look
    /// like a fresh buffer attach to the scene importer. Re-importing here turns every
    /// frame-callback, damage-only, or viewport-only commit into an unnecessary GPU
    /// upload and can dereference a wl_buffer the client has already destroyed.
    @Test func stateOnlySurfaceCommitPreservesBufferWithoutReattaching() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        let scene = RecordingSurfaceScene()
        compositor.sceneDelegate = scene
        compositor.register(in: router)

        let client = try #require(
            WaylandTestClient(display: router.display))
        let globals = client.globals()
        let shmID: UInt32 = 3
        let compositorID: UInt32 = 4
        let poolID: UInt32 = 5
        let bufferID: UInt32 = 6
        let surfaceID: UInt32 = 7

        var setup = WireBuilder()
        try bind(&setup, "wl_shm", shmID, globals)
        try bind(
            &setup, "wl_compositor", compositorID, globals)
        let fd = try appendShmBuffer(
            &setup, shmId: shmID, poolId: poolID,
            bufId: bufferID, width: 4, height: 3,
            stride: 16, format: 0)
        setup.message(object: compositorID, opcode: 0) {
            $0.newId(surfaceID)
        }
        try client.send(setup, fds: fd)
        client.pump()
        _ = client.drainEvents()

        var commits = WireBuilder()
        commits.message(object: surfaceID, opcode: 1) {
            $0.object(bufferID)
            $0.int(0)
            $0.int(0)
        }
        commits.message(object: surfaceID, opcode: 6) { _ in }
        commits.message(object: surfaceID, opcode: 2) {
            $0.int(0)
            $0.int(0)
            $0.int(1)
            $0.int(1)
        }
        commits.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(commits))
        client.pump()

        #expect(scene.commits.count == 2)
        let first = try #require(scene.commits.first)
        let second = try #require(scene.commits.last)
        #expect(first.bufferAttached)
        #expect(first.bufferPixelSize.width == 4)
        #expect(first.bufferPixelSize.height == 3)
        #expect(!second.bufferAttached)
        #expect(second.bufferPixelSize == first.bufferPixelSize)
        #expect(second.bufferGeneration == first.bufferGeneration)
        let original = try #require(first.buffer)
        #expect(second.buffer?.handle.identifiesSameObject(as: original.handle) == true)
        #expect(
            second.surfaceDamage == [
                WlRect(x: 0, y: 0, width: 1, height: 1)
            ])
    }

    private final class PreferredScaleProbe: PreferredScaleSink {
        var lastScale120: UInt32?
        func sendPreferredScale(_ scale120: UInt32) { lastScale120 = scale120 }
    }

    /// Fractional scaling has two distinct protocol representations: wl_output.scale
    /// is integer-only, while xdg-output geometry and wp_fractional_scale must retain
    /// the compositor's exact scale. Rounding 1.5 up to 2 made full-width layer-shell
    /// surfaces cover only part of the physical output.
    @Test func fractionalOutputPreservesLogicalGeometryAndPreferredScale() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let output = WlOutput(
            state: testOutput(
                id: 822, physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 3840,
                pixelHeight: 2160, refreshMhz: 120_000, fractionalScale: 1.5, name: "DP-1"))
        compositor.addOutput(output)

        #expect(output.logicalRect.width == 2560)
        #expect(output.logicalRect.height == 1440)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compId: UInt32 = 3
        let surfaceId: UInt32 = 4
        var requests = WireBuilder()
        try bind(&requests, "wl_compositor", compId, globals)
        requests.message(object: compId, opcode: 0) { $0.newId(surfaceId) }
        #expect(client.send(requests))
        client.pump()

        let surface = try #require(
            surface(
                in: compositor, withWireObjectID: surfaceId))
        let probe = PreferredScaleProbe()
        surface.fractionalScaleSink = probe
        surface.updateEnteredOutputs([822])
        #expect(probe.lastScale120 == 180)
    }

    @Test func outputUpdateRefreshesBindingsAndRemovalWithdrawsGlobal() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let xdgOutputManager = XdgOutputManager()
        xdgOutputManager.register(in: router)
        let output = WlOutput(
            state: testOutput(
                id: 701, x: 0, y: 0, physicalWidthMM: 500, physicalHeightMM: 300, pixelWidth: 1_920,
                pixelHeight: 1_080, refreshMhz: 60_000, name: "DP-1"))
        #expect(output.register(in: router))
        compositor.addOutput(output)

        let client = try #require(
            WaylandTestClient(display: router.display))
        let globals = client.globals()
        let outputGlobal = try #require(
            globals.first { $0.interface == "wl_output" })
        let outputID: UInt32 = 3
        let managerID: UInt32 = 4
        let xdgOutputID: UInt32 = 5
        var bindRequest = WireBuilder()
        try bind(
            &bindRequest, "wl_output", outputID, globals)
        try bind(
            &bindRequest, "zxdg_output_manager_v1",
            managerID, globals)
        bindRequest.message(object: managerID, opcode: 1) {
            $0.newId(xdgOutputID)
            $0.object(outputID)
        }
        #expect(client.send(bindRequest))
        client.pump()
        _ = client.drainEvents()

        output.apply(
            testOutput(
                id: 701, x: 1_920, y: 40, physicalWidthMM: 600, physicalHeightMM: 340,
                pixelWidth: 3_840, pixelHeight: 2_160, refreshMhz: 59_940, fractionalScale: 1.5,
                name: "DP-1"))
        router.flushClients()
        let updated = client.drainEvents()
        let geometry = try #require(
            WireMessage.first(
                updated, object: outputID, opcode: 0))
        #expect(Int32(bitPattern: geometry.u32(0)) == 1_920)
        #expect(Int32(bitPattern: geometry.u32(4)) == 40)
        let mode = try #require(
            WireMessage.first(
                updated, object: outputID, opcode: 1))
        #expect(Int32(bitPattern: mode.u32(4)) == 3_840)
        #expect(Int32(bitPattern: mode.u32(8)) == 2_160)
        #expect(Int32(bitPattern: mode.u32(12)) == 59_940)
        let scale = try #require(
            WireMessage.first(
                updated, object: outputID, opcode: 3))
        #expect(Int32(bitPattern: scale.u32(0)) == 2)
        let logicalPosition = try #require(
            WireMessage.first(
                updated, object: xdgOutputID, opcode: 0))
        #expect(
            Int32(bitPattern: logicalPosition.u32(0))
                == 1_920)
        #expect(
            Int32(bitPattern: logicalPosition.u32(4))
                == 40)
        let logicalSize = try #require(
            WireMessage.first(
                updated, object: xdgOutputID, opcode: 1))
        #expect(
            Int32(bitPattern: logicalSize.u32(0))
                == 2_560)
        #expect(
            Int32(bitPattern: logicalSize.u32(4))
                == 1_440)

        #expect(compositor.prepareOutputRemoval(id: 701))
        router.flushClients()
        #expect(
            WireMessage.first(
                client.drainEvents(), object: 2,
                opcode: 1) == nil,
            "prepare must retain the global for window migration")
        _ = compositor.finishOutputRemoval(id: 701)
        router.flushClients()
        let removed = try #require(
            WireMessage.first(
                client.drainEvents(), object: 2, opcode: 1))
        #expect(removed.u32(0) == outputGlobal.name)
    }

    /// A client may destroy a wl_buffer after committing it. Replacing that content
    /// later must not send wl_buffer.release through the now-freed wl_resource.
    /// Regression guard for the profile-session SIGSEGV in wl_resource_post_event.
    @Test func replacingDestroyedCurrentBufferDoesNotUseFreedResource() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let shmId: UInt32 = 3
        let compId: UInt32 = 4
        let surfId: UInt32 = 5
        let poolA: UInt32 = 6
        let bufA: UInt32 = 7
        let poolB: UInt32 = 8
        let bufB: UInt32 = 9

        var bindings = WireBuilder()
        try bind(&bindings, "wl_shm", shmId, globals)
        try bind(&bindings, "wl_compositor", compId, globals)
        bindings.message(object: compId, opcode: 0) { $0.newId(surfId) }
        #expect(client.send(bindings))
        client.pump()
        _ = client.drainEvents()

        var createA = WireBuilder()
        let fdA = try appendShmBuffer(
            &createA, shmId: shmId, poolId: poolA, bufId: bufA,
            width: 4, height: 4, stride: 16, format: 0)
        try client.send(createA, fds: fdA)

        var createB = WireBuilder()
        let fdB = try appendShmBuffer(
            &createB, shmId: shmId, poolId: poolB, bufId: bufB,
            width: 4, height: 4, stride: 16, format: 0)
        try client.send(createB, fds: fdB)
        client.pump()

        var firstCommit = WireBuilder()
        firstCommit.message(object: surfId, opcode: 1) {
            $0.object(bufA)
            $0.int(0)
            $0.int(0)
        }
        firstCommit.message(object: surfId, opcode: 6) { _ in }
        #expect(client.send(firstCommit))
        client.pump()

        // Destroy A's wire object, then replace its still-current content with B.
        // The old implementation retained bufA's raw wl_resource pointer here and
        // crashed in wl_buffer_send_release while dispatching the second commit.
        var replace = WireBuilder()
        replace.message(object: bufA, opcode: 0) { _ in }  // wl_buffer.destroy
        replace.message(object: surfId, opcode: 1) {
            $0.object(bufB)
            $0.int(0)
            $0.int(0)
        }
        replace.message(object: surfId, opcode: 6) { _ in }
        #expect(client.send(replace))
        client.pump()

        let surface = try #require(
            surface(
                in: compositor, withWireObjectID: surfId))
        #expect(surface.hasCurrentBuffer)
        let currentBufferID = surface.currentBuffer?.objectID
        #expect(currentBufferID == bufB)
    }

    /// A buffer rejected before renderer ownership is immediately reusable, but its
    /// later replacement must not emit a second wl_buffer.release. This exercises the
    /// exact-once failure transition independently of any hardware import backend.
    @Test func reapplyingCursorUsesCommittedPixelsUntilNextAttachment() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_shm", 3, globals)
        try bind(&setup, "wl_compositor", 4, globals)
        setup.message(object: 4, opcode: 0) { $0.newId(5) }
        let fd = try appendShmBuffer(
            &setup, shmId: 3, poolId: 6, bufId: 7,
            width: 1, height: 2, stride: 8, format: 0)
        func paint(_ byte: UInt8) throws {
            let pixels = [UInt8](repeating: byte, count: 16)
            let count = pixels.withUnsafeBytes { unsafe pwrite(fd.rawValue, $0.baseAddress, 16, 0) }
            try #require(count == 16)
        }
        try paint(17)
        try client.send(setup, fds: fd)
        client.pump()
        let target = try #require(surface(in: compositor, withWireObjectID: 5))
        let cursor = graph.model.pointerCursorSurface
        cursor.bind(surfaceId: target.objectId, hotspotX: 0, hotspotY: 0)
        var attach = WireBuilder()
        attach.message(object: 5, opcode: 1) {
            $0.object(7)
            $0.int(0)
            $0.int(0)
        }
        attach.message(object: 5, opcode: 6) { _ in }
        #expect(client.send(attach))
        client.pump()
        cursor.applyCommittedImage(target)
        router.flushClients()
        try #require(WireMessage.first(client.drainEvents(), object: 7, opcode: 0) != nil)
        let original = [UInt8](repeating: 17, count: 8)
        #expect(graph.server.cursor.pixels == original)
        try paint(42)
        cursor.clear()
        cursor.bind(surfaceId: target.objectId, hotspotX: 0, hotspotY: 1)
        #expect(cursor.reapplyCurrent(from: compositor))
        #expect(graph.server.cursor.pixels == original)
        #expect(graph.server.cursor.image?.hotSpotY == 1)
        #expect(client.send(attach))
        client.pump()
        cursor.applyCommittedImage(target)
        #expect(graph.server.cursor.pixels == [UInt8](repeating: 42, count: 8))
    }

    @Test func overlappingUsesReleaseTheBufferOnlyAfterBothCommitsFinish() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        try #require(globals.contains { $0.interface == "wl_compositor" && $0.version == 7 })
        var setup = WireBuilder()
        try bind(&setup, "wl_shm", 3, globals)
        try bind(&setup, "wl_compositor", 4, globals)
        for id: UInt32 in [5, 6] {
            setup.message(object: 4, opcode: 0) { $0.newId(id) }
        }
        let fd = try appendShmBuffer(
            &setup, shmId: 3, poolId: 7, bufId: 8,
            width: 4, height: 4, stride: 16, format: 0)
        for id: UInt32 in [5, 6] {
            setup.message(object: id, opcode: 11) { $0.newId(id == 5 ? 9 : 11) }
            setup.message(object: id, opcode: 1) {
                $0.object(8)
                $0.int(0)
                $0.int(0)
            }
            if id == 5 {
                setup.message(object: id, opcode: 11) { $0.newId(10) }
            }
            setup.message(object: id, opcode: 6) { _ in }
        }
        try client.send(setup, fds: fd)
        client.pump()
        let first = try #require(surface(in: compositor, withWireObjectID: 5))
        let second = try #require(surface(in: compositor, withWireObjectID: 6))
        #expect(first.hasCurrentBuffer && second.hasCurrentBuffer)
        first.releaseCurrentBufferImmediately()
        first.releaseCurrentBufferImmediately()
        router.flushClients()
        let releases = client.drainEvents().filter { $0.objectId >= 8 && $0.opcode == 0 }
        #expect(releases.map { $0.objectId } == [9, 10, 8, 11])
        for event in releases where event.objectId != 8 { #expect(event.u32(0) == 0) }
        second.releaseCurrentBufferImmediately()
        router.flushClients()
        #expect(client.drainEvents().isEmpty)
    }

    @Test func immediatelyReusableBufferIsReleasedExactlyOnce() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let shmID: UInt32 = 3
        let compositorID: UInt32 = 4
        let surfaceID: UInt32 = 5
        let poolA: UInt32 = 6
        let bufferA: UInt32 = 7
        let poolB: UInt32 = 8
        let bufferB: UInt32 = 9

        var setup = WireBuilder()
        try bind(&setup, "wl_shm", shmID, globals)
        try bind(&setup, "wl_compositor", compositorID, globals)
        setup.message(object: compositorID, opcode: 0) { $0.newId(surfaceID) }
        #expect(client.send(setup))
        client.pump()
        _ = client.drainEvents()

        var createA = WireBuilder()
        let fdA = try appendShmBuffer(
            &createA, shmId: shmID, poolId: poolA, bufId: bufferA,
            width: 4, height: 4, stride: 16, format: 0)
        try client.send(createA, fds: fdA)
        var createB = WireBuilder()
        let fdB = try appendShmBuffer(
            &createB, shmId: shmID, poolId: poolB, bufId: bufferB,
            width: 4, height: 4, stride: 16, format: 0)
        try client.send(createB, fds: fdB)
        client.pump()
        _ = client.drainEvents()

        var attachA = WireBuilder()
        attachA.message(object: surfaceID, opcode: 1) {
            $0.object(bufferA)
            $0.int(0)
            $0.int(0)
        }
        attachA.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(attachA))
        client.pump()
        let snapshots = client.drainEvents()

        let surface = try #require(
            surface(
                in: compositor, withWireObjectID: surfaceID))
        surface.releaseCurrentBufferImmediately()
        surface.releaseCurrentBufferImmediately()
        router.flushClients()
        let failedEvents = snapshots + client.drainEvents()
        #expect(failedEvents.filter { $0.objectId == bufferA && $0.opcode == 0 }.count == 1)

        var attachB = WireBuilder()
        attachB.message(object: surfaceID, opcode: 1) {
            $0.object(bufferB)
            $0.int(0)
            $0.int(0)
        }
        attachB.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(attachB))
        client.pump()
        #expect(WireMessage.first(client.drainEvents(), object: bufferA, opcode: 0) == nil)
    }

    @Test func importedDmabufReleaseWaitsForRendererRetirement() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let dmabuf = ZwpLinuxDmabuf()
        let dmabufDelegate = AcceptingDmabufDelegate()
        dmabuf.delegate = dmabufDelegate
        dmabuf.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compID: UInt32 = 3
        let dmaID: UInt32 = 4
        let surfaceID: UInt32 = 5
        let paramsA: UInt32 = 6
        let bufferA: UInt32 = 7
        let paramsB: UInt32 = 8
        let bufferB: UInt32 = 9
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", compID, globals)
        try bind(&setup, "zwp_linux_dmabuf_v1", dmaID, globals)
        setup.message(object: compID, opcode: 0) { $0.newId(surfaceID) }
        #expect(client.send(setup))
        client.pump()
        _ = client.drainEvents()

        func createBuffer(paramsID: UInt32, bufferID: UInt32) throws {
            let fd = unsafe memfd_create("bitmeadow-retirement-test", 0)
            try #require(fd >= 0)
            try #require(ftruncate(fd, 256) == 0)
            let ownedFD = OwnedTestFD(fd)
            var request = WireBuilder()
            request.message(object: dmaID, opcode: 1) { $0.newId(paramsID) }
            request.message(object: paramsID, opcode: 1) {
                $0.uint(0)
                $0.uint(0)
                $0.uint(64)
                $0.uint(0)
                $0.uint(0)
            }
            request.message(object: paramsID, opcode: 3) {
                $0.newId(bufferID)
                $0.int(4)
                $0.int(4)
                $0.uint(testDrmFormatXrgb8888)
                $0.uint(0)
            }
            try client.send(request, fds: ownedFD)
            client.pump()
            _ = client.drainEvents()
        }
        try createBuffer(paramsID: paramsA, bufferID: bufferA)
        try createBuffer(paramsID: paramsB, bufferID: bufferB)

        var first = WireBuilder()
        first.message(object: surfaceID, opcode: 1) {
            $0.object(bufferA)
            $0.int(0)
            $0.int(0)
        }
        first.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(first))
        client.pump()
        let surface = try #require(
            surface(
                in: compositor, withWireObjectID: surfaceID))
        let firstUse = try #require(surface.takeBufferUse())
        _ = client.drainEvents()

        // Reattaching the same buffer makes a second renderer generation.
        // Its earlier completion cannot give the client its storage back.
        #expect(client.send(first))
        client.pump()
        let secondUse = try #require(surface.takeBufferUse())
        secondUse.finish()
        secondUse.finish()
        router.flushClients()
        #expect(WireMessage.first(client.drainEvents(), object: bufferA, opcode: 0) == nil)

        var replace = WireBuilder()
        replace.message(object: surfaceID, opcode: 1) {
            $0.object(bufferB)
            $0.int(0)
            $0.int(0)
        }
        replace.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(replace))
        client.pump()
        #expect(WireMessage.first(client.drainEvents(), object: bufferA, opcode: 0) == nil)

        let replacement = try #require(surface.takeBufferUse())
        firstUse.finish()
        router.flushClients()
        #expect(WireMessage.first(client.drainEvents(), object: bufferA, opcode: 0) != nil)

        var destroy = WireBuilder()
        destroy.message(object: surfaceID, opcode: 0) { _ in }
        #expect(client.send(destroy))
        client.pump()
        #expect(WireMessage.first(client.drainEvents(), object: bufferB, opcode: 0) == nil)
        replacement.finish()
        router.flushClients()
        #expect(WireMessage.first(client.drainEvents(), object: bufferB, opcode: 0) != nil)
        withExtendedLifetime(surface) {}

    }

    /// A wl_surface with a committed buffer cannot become a layer surface:
    /// already_constructed (value 2 on the zwlr_layer_shell_v1). Regression guard.
    @Test func layerShellRejectsBufferedSurface() throws {
        let router = try #require(BitmeadowWaylandRouter())
        graph.compositor().register(in: router)
        WlOutput(
            state: testOutput(
                physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 1920, pixelHeight: 1080,
                refreshMhz: 60000, name: "DP-1")
        ).register(in: router)
        ZwlrLayerShell(display: router.display).register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let shmId: UInt32 = 3
        let compId: UInt32 = 4
        let outId: UInt32 = 5
        let lsId: UInt32 = 6
        let poolId: UInt32 = 7
        let bufId: UInt32 = 8
        let surfId: UInt32 = 9
        let layerId: UInt32 = 10

        var a = WireBuilder()
        try bind(&a, "wl_shm", shmId, globals)
        try bind(&a, "wl_compositor", compId, globals)
        try bind(&a, "wl_output", outId, globals)
        try bind(&a, "zwlr_layer_shell_v1", lsId, globals)
        let fd = try appendShmBuffer(
            &a, shmId: shmId, poolId: poolId, bufId: bufId,
            width: 4, height: 4, stride: 16, format: 0)
        a.message(object: compId, opcode: 0) { $0.newId(surfId) }  // create_surface
        a.message(object: surfId, opcode: 1) {
            $0.object(bufId)
            $0.int(0)
            $0.int(0)
        }  // attach
        a.message(object: surfId, opcode: 6) { _ in }  // commit → surface has a buffer
        try client.send(a, fds: fd)
        client.pump()
        _ = client.drainEvents()

        // Now try to make it a layer surface — must be rejected.
        var b = WireBuilder()
        b.message(object: lsId, opcode: 0) {
            $0.newId(layerId)
            $0.object(surfId)
            $0.object(outId)
            $0.uint(2)
            $0.string("panel")
        }
        client.send(b)
        client.pump()
        let err = try #require(
            WireError.first(client.drainEvents()), "expected already_constructed")
        #expect(err.objectID == lsId)
        #expect(err.code == 2)  // already_constructed
    }

    /// The foreign-toplevel minimize *routing* fix: `unset_minimized` (and activate)
    /// must restore a minimized window. Exercises `RouterWindowDriver.foreignSetMinimized`
    /// directly — before the fix, the `false` branch was a no-op and `window.minimized`
    /// had no path back, so this would leave the window stranded.
    @MainActor @Test func foreignToplevelUnminimizeRestoresWindow() throws {
        let graph = WaylandTestGraph()
        let compositor = graph.compositor()
        let seat = graph.seat(display: graph.display)
        let driver = RouterWindowDriver(
            seatDriver: RouterSeatDriver(
                seat: seat, compositor: compositor, model: graph.model),
            compositor: compositor,
            model: graph.model)
        let server = graph.server

        let id = graph.windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(1))
        let window = try #require(server.window(id: id))
        window.managedAppWindow = true
        window.surfaceObjectId = 7777
        window.mapped = true

        driver.foreignSetMinimized(windowID: window.id, true)
        #expect(window.minimized, "set_minimized should hide the window")
        driver.foreignSetMinimized(windowID: window.id, false)
        #expect(
            !window.minimized, "unset_minimized must restore the window (was a permanent dead-end)")
    }

    // MARK: - session-lock

    private final class LockGateStub: SessionLockDelegate {
        var began = false
        func sessionLockBegin() -> Bool {
            began = true
            return true
        }
        var ended = false
        var mapped: WlSurfaceID?
        func sessionLockEnd() { ended = true }
        func sessionLockSurfaceMapped(_ surface: WlSurface, output: WlOutput?) {
            mapped = surface.id
        }
        var unmapped: [UInt32] = []
        func sessionLockSurfaceUnmapped(surfaceID: UInt32) { unmapped.append(surfaceID) }
    }

    /// A lock surface whose output leaves shows no longer and stays the
    /// client's to destroy: the object is not deleted under the client, whose
    /// own destroy then meets no error.
    @Test func sessionLockSurfaceOutlivesItsOutput() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let output = WlOutput(
            state: testOutput(id: 9, pixelWidth: 64, pixelHeight: 48, name: "LOCK-1"))
        output.register(in: router)
        compositor.addOutput(output)
        let gate = LockGateStub()
        let lockMgr = SessionLockManager(display: router.display)
        lockMgr.delegate = gate
        lockMgr.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let shmId: UInt32 = 3
        let compId: UInt32 = 4
        let outId: UInt32 = 5
        let mgrId: UInt32 = 6
        let lock1: UInt32 = 7
        let poolId: UInt32 = 8
        let bufId: UInt32 = 9
        let surfId: UInt32 = 10
        let lsurf: UInt32 = 11

        var a = WireBuilder()
        try bind(&a, "wl_shm", shmId, globals)
        try bind(&a, "wl_compositor", compId, globals)
        try bind(&a, "wl_output", outId, globals)
        try bind(&a, "ext_session_lock_manager_v1", mgrId, globals)
        a.message(object: mgrId, opcode: 1) { $0.newId(lock1) }  // lock
        let fd = try appendShmBuffer(
            &a, shmId: shmId, poolId: poolId, bufId: bufId,
            width: 64, height: 48, stride: 256, format: 0)
        a.message(object: compId, opcode: 0) { $0.newId(surfId) }
        a.message(object: lock1, opcode: 1) {
            $0.newId(lsurf)
            $0.object(surfId)
            $0.object(outId)
        }  // get_lock_surface
        try client.send(a, fds: fd)
        client.pump()
        let configure = try #require(
            WireMessage.first(client.drainEvents(), object: lsurf, opcode: 0), "no configure")

        var b = WireBuilder()
        b.message(object: lsurf, opcode: 1) { $0.uint(configure.u32(0)) }  // ack_configure
        b.message(object: surfId, opcode: 1) {
            $0.object(bufId)
            $0.int(0)
            $0.int(0)
        }
        b.message(object: surfId, opcode: 6) { _ in }
        client.send(b)
        client.pump()
        _ = client.drainEvents()
        let target = try #require(surface(in: compositor, withWireObjectID: surfId))
        #expect(gate.mapped == target.id)

        // wl_display.delete_id is event 1 of object 1.
        func deleted(_ events: [WireMessage]) -> Bool {
            events.contains { $0.objectId == 1 && $0.opcode == 1 && $0.u32(0) == lsurf }
        }
        compositor.prepareOutputRemoval(id: output.outputId)
        client.pump()
        let afterRemoval = client.drainEvents()
        #expect(gate.unmapped == [target.objectId])
        #expect(!deleted(afterRemoval), "the lock surface was deleted under its client")

        // What the client still sends before it learns of the removal is
        // accepted, and its destroy deletes the object.
        var c = WireBuilder()
        c.message(object: lsurf, opcode: 1) { $0.uint(configure.u32(0)) }  // ack_configure
        c.message(object: surfId, opcode: 6) { _ in }
        c.message(object: lsurf, opcode: 0) { _ in }  // destroy
        client.send(c)
        client.pump()
        let afterDestroy = client.drainEvents()
        #expect(WireError.first(afterDestroy) == nil)
        #expect(deleted(afterDestroy))
        #expect(gate.unmapped == [target.objectId])
    }

    /// A denied second locker is inert: it receives `finished` and any further
    /// `get_lock_surface` is ignored (no configure), so it cannot map a lock surface
    /// behind the granted lock. The granted first lock still configures normally.
    @Test func sessionLockSecondLockerIsInert() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        WlOutput(
            state: testOutput(
                physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 64, pixelHeight: 48,
                refreshMhz: 60000, name: "LOCK-1")
        ).register(in: router)
        let gate = LockGateStub()
        let lockMgr = SessionLockManager(display: router.display)
        lockMgr.delegate = gate
        lockMgr.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compId: UInt32 = 3
        let outId: UInt32 = 4
        let mgrId: UInt32 = 5
        let lock1: UInt32 = 6
        let lock2: UInt32 = 7
        let surf1: UInt32 = 8
        let surf2: UInt32 = 9
        let ls1: UInt32 = 10
        let ls2: UInt32 = 11

        var a = WireBuilder()
        try bind(&a, "wl_compositor", compId, globals)
        try bind(&a, "wl_output", outId, globals)
        try bind(&a, "ext_session_lock_manager_v1", mgrId, globals)
        a.message(object: mgrId, opcode: 1) { $0.newId(lock1) }  // lock (granted)
        a.message(object: mgrId, opcode: 1) { $0.newId(lock2) }  // lock (denied → finished + inert)
        a.message(object: compId, opcode: 0) { $0.newId(surf1) }
        a.message(object: compId, opcode: 0) { $0.newId(surf2) }
        // get_lock_surface(id, surface, output) on each lock.
        a.message(object: lock1, opcode: 1) {
            $0.newId(ls1)
            $0.object(surf1)
            $0.object(outId)
        }
        a.message(object: lock2, opcode: 1) {
            $0.newId(ls2)
            $0.object(surf2)
            $0.object(outId)
        }
        client.send(a)
        client.pump()
        let events = client.drainEvents()

        #expect(gate.began)
        // lock2 was denied.
        #expect(
            WireMessage.first(events, object: lock2, opcode: 1) != nil, "lock2 should be finished")
        // The granted lock's surface is configured (ext_session_lock_surface_v1.configure = op 0).
        #expect(
            WireMessage.first(events, object: ls1, opcode: 0) != nil,
            "granted lock surface must configure")
        // The inert lock's get_lock_surface is ignored — no configure on ls2.
        #expect(
            WireMessage.first(events, object: ls2, opcode: 0) == nil,
            "inert lock must not configure a surface")
    }

    @Test(arguments: [false, true])
    func sessionLockMappingRequiresConfiguredBuffer(matching: Bool) throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        WlOutput(
            state: testOutput(
                physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 64, pixelHeight: 48,
                refreshMhz: 60000, name: "LOCK-1")
        ).register(in: router)
        let gate = LockGateStub()
        let lockMgr = SessionLockManager(display: router.display)
        lockMgr.delegate = gate
        lockMgr.register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let shmId: UInt32 = 3
        let compId: UInt32 = 4
        let outId: UInt32 = 5
        let mgrId: UInt32 = 6
        let lock1: UInt32 = 7
        let poolId: UInt32 = 8
        let bufId: UInt32 = 9
        let surfId: UInt32 = 10
        let lsurf: UInt32 = 11

        var a = WireBuilder()
        try bind(&a, "wl_shm", shmId, globals)
        try bind(&a, "wl_compositor", compId, globals)
        try bind(&a, "wl_output", outId, globals)
        try bind(&a, "ext_session_lock_manager_v1", mgrId, globals)
        a.message(object: mgrId, opcode: 1) { $0.newId(lock1) }  // lock (granted)
        let width: Int32 = matching ? 64 : 4
        let fd = try appendShmBuffer(
            &a, shmId: shmId, poolId: poolId, bufId: bufId,
            width: width, height: matching ? 48 : 4, stride: 4 * width, format: 0)
        a.message(object: compId, opcode: 0) { $0.newId(surfId) }
        a.message(object: lock1, opcode: 1) {
            $0.newId(lsurf)
            $0.object(surfId)
            $0.object(outId)
        }  // get_lock_surface
        try client.send(a, fds: fd)
        client.pump()
        let configured = client.drainEvents()

        let cfg = try #require(
            WireMessage.first(configured, object: lsurf, opcode: 0), "no configure")
        let serial = cfg.u32(0)
        #expect(cfg.u32(4) == 64 && cfg.u32(8) == 48)  // configured to the output

        var b = WireBuilder()
        b.message(object: lsurf, opcode: 1) { $0.uint(serial) }  // ack_configure
        b.message(object: surfId, opcode: 1) {
            $0.object(bufId)
            $0.int(0)
            $0.int(0)
        }
        b.message(object: surfId, opcode: 6) { _ in }
        client.send(b)
        client.pump()
        let events = client.drainEvents()
        #expect(!gate.ended)
        #expect(WireMessage.first(configured + events, object: lock1, opcode: 0) == nil)
        guard matching else {
            let error = try #require(WireError.first(events))
            #expect(error.objectID == lsurf)
            #expect(error.code == 2)
            #expect(gate.mapped == nil)
            return
        }
        let target = try #require(surface(in: compositor, withWireObjectID: surfId))
        #expect(gate.mapped == target.id)
        let lock = try #require(lockMgr.currentLock)
        lock.emitLocked()
        lock.emitLocked()
        let locked = client.drainEvents().filter { $0.objectId == lock1 }
        #expect(locked.map(\.opcode) == [0])
        var unlock = WireBuilder()
        unlock.message(object: lock1, opcode: 2) { _ in }
        try #require(client.send(unlock))
        client.pump()
        #expect(gate.ended)
        #expect(lockMgr.currentLock == nil)
    }

    // MARK: - present tick (M0: the live driver for wl_surface.frame + wp_presentation_feedback)

    /// An accepted frame freezes the exact sampled surface commit, and only the
    /// matching page flip completes its presentation feedback; the callback
    /// completes at submission so the client can draw during the flip.
    @MainActor @Test func presentTickDeliversFrameCallbackAndFeedback() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        // wired by WaylandRouterRuntime live; the present tick routes through it
        router.compositor = compositor
        WpPresentation().register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let compId: UInt32 = 3
        let presId: UInt32 = 4
        let surfId: UInt32 = 5
        let cbId: UInt32 = 6
        let fbId: UInt32 = 7

        var a = WireBuilder()
        try bind(&a, "wl_compositor", compId, globals)
        try bind(&a, "wp_presentation", presId, globals)
        a.message(object: compId, opcode: 0) { $0.newId(surfId) }  // create_surface
        a.message(object: surfId, opcode: 3) { $0.newId(cbId) }  // wl_surface.frame(callback)
        a.message(object: presId, opcode: 1) {
            $0.object(surfId)
            $0.newId(fbId)
        }  // wp_presentation.feedback
        a.message(object: surfId, opcode: 6) { _ in }  // commit (latches both)
        client.send(a)
        client.pump()
        _ = client.drainEvents()  // discard bind/create acks

        let surface = try #require(
            surface(
                in: compositor, withWireObjectID: surfId))
        surface.renderClientSurfaceID = 99
        surface.renderClientSurfaceID = 100
        compositor.submitFrame(
            outputID: 1, outputGeneration: 2, submissionID: 2,
            contributions: [.sampled(99)],
            shownRootSurfaceIDs: [])
        compositor.presentSubmittedFrame(
            .init(outputID: 1, outputGeneration: 2, serial: 2),
            timestampNs: 6_000_000_123,
            refreshNs: 16_666_666, sequence: 41, flags: 0xf)
        #expect(client.drainEvents().isEmpty)

        compositor.submitFrame(
            outputID: 1, outputGeneration: 2, submissionID: 3,
            contributions: [.sampled(100), .sampled(100)],
            shownRootSurfaceIDs: [surface.objectId])
        let submitted = client.drainEvents()
        #expect(WireMessage.first(submitted, object: cbId, opcode: 0) != nil)
        #expect(WireMessage.first(submitted, object: fbId, opcode: 1) == nil)
        compositor.presentSubmittedFrame(
            .init(outputID: 1, outputGeneration: 2, serial: 3),
            timestampNs: 7_000_000_123,
            refreshNs: 16_666_666, sequence: 42, flags: 0xf)
        let events = client.drainEvents()

        #expect(WireMessage.first(events, object: cbId, opcode: 0) == nil)
        // wp_presentation_feedback.presented with the 64-bit timestamp/seq split into hi/lo.
        let p = try #require(WireMessage.first(events, object: fbId, opcode: 1), "no presented")
        #expect(p.u32(0) == 0)  // tv_sec_hi
        #expect(p.u32(4) == 7)  // tv_sec_lo  (7_000_000_123 ns → 7 s)
        #expect(p.u32(8) == 123)  // tv_nsec
        #expect(p.u32(12) == 16_666_666)  // refresh
        #expect(p.u32(16) == 0)  // seq_hi
        #expect(p.u32(20) == 42)  // seq_lo
        #expect(p.u32(24) == 0x7)  // composition cannot claim zero copy
    }

    @MainActor @Test(arguments: [false, true], [false, true])
    func presentationFeedbackUsesOnlyTheChosenOutputsBindings(
        reverseSubmit: Bool, reverseFlip: Bool
    ) throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        router.compositor = compositor
        WpPresentation().register(in: router)
        let first = WlOutput(
            state: testOutput(
                id: 11, physicalWidthMM: 500, physicalHeightMM: 300, pixelWidth: 1_920,
                pixelHeight: 1_080, refreshMhz: 60_000, name: "A"))
        let second = WlOutput(
            state: testOutput(
                id: 22, physicalWidthMM: 500, physicalHeightMM: 300, pixelWidth: 1_920,
                pixelHeight: 1_080, refreshMhz: 60_000, name: "B"))
        #expect(first.register(in: router))
        #expect(second.register(in: router))
        compositor.addOutput(first)
        compositor.addOutput(second)

        let client = try #require(
            WaylandTestClient(display: router.display))
        let globals = client.globals()
        let outputGlobals = globals.filter {
            $0.interface == "wl_output"
        }
        #expect(outputGlobals.count == 2)
        let compositorID: UInt32 = 3
        let presentationID: UInt32 = 4
        let outputAID: UInt32 = 5
        let outputBID: UInt32 = 6
        let duplicateA: UInt32 = 7
        let surfaceID: UInt32 = 8
        let feedbackID: UInt32 = 9
        var setup = WireBuilder()
        try bind(
            &setup, "wl_compositor", compositorID, globals)
        try bind(
            &setup, "wp_presentation", presentationID, globals)
        setup.message(object: 2, opcode: 0) {
            $0.uint(outputGlobals[0].name)
            $0.string("wl_output")
            $0.uint(outputGlobals[0].version)
            $0.newId(outputAID)
        }
        setup.message(object: 2, opcode: 0) {
            $0.uint(outputGlobals[1].name)
            $0.string("wl_output")
            $0.uint(outputGlobals[1].version)
            $0.newId(outputBID)
        }
        setup.message(object: 2, opcode: 0) {
            $0.uint(outputGlobals[0].name)
            $0.string("wl_output")
            $0.uint(outputGlobals[0].version)
            $0.newId(duplicateA)
        }
        setup.message(object: compositorID, opcode: 0) {
            $0.newId(surfaceID)
        }
        setup.message(object: presentationID, opcode: 1) {
            $0.object(surfaceID)
            $0.newId(feedbackID)
        }
        setup.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(setup))
        client.pump()
        _ = client.drainEvents()

        let surface = try #require(
            surface(
                in: compositor, withWireObjectID: surfaceID))
        surface.renderClientSurfaceID = 101
        surface.presentation.selectOutput(11)
        let outputsInOrder: [UInt64] = [11, 22]
        for output in reverseSubmit ? outputsInOrder.reversed() : outputsInOrder {
            compositor.submitFrame(
                outputID: output, outputGeneration: 1,
                submissionID: output == 11 ? 100 : 200,
                contributions: [.sampled(101)], shownRootSurfaceIDs: [])
        }
        func secondary() {
            compositor.presentSubmittedFrame(
                .init(outputID: 22, outputGeneration: 1, serial: 200),
                timestampNs: reverseFlip ? 5_000_000_050 : 5_000_000_200,
                refreshNs: 6_944_444, sequence: 9, flags: 1)
            #expect(client.drainEvents().allSatisfy { $0.objectId != feedbackID })
        }
        if reverseFlip { secondary() }
        compositor.presentSubmittedFrame(
            .init(outputID: 11, outputGeneration: 1, serial: 100),
            timestampNs: 5_000_000_100,
            refreshNs: 16_666_666,
            sequence: 8,
            flags: 1)
        let events = client.drainEvents()
        let outputs = events.filter { $0.objectId == feedbackID && $0.opcode == 0 }
        #expect(outputs.count == 2)
        #expect(Set(outputs.map { $0.u32(0) }) == [outputAID, duplicateA])
        let timing = try #require(WireMessage.first(events, object: feedbackID, opcode: 1))
        #expect(timing.u32(8) == 100)
        #expect(timing.u32(20) == 8)
        #expect(timing.u32(12) == 16_666_666)
        if !reverseFlip { secondary() }
    }
    @MainActor @Test func flipCompletionDoesNotEstablishAHardwareClock() {
        for variable in [false, true] {
            let base: WpPresentationFeedbackKind = variable ? [.vsync] : [.vsync, .fixedRate]
            let physical = WaylandRuntime.presentationFlags(
                variableRefresh: variable, hardwareFlip: true)
            let virtual = WaylandRuntime.presentationFlags(
                variableRefresh: variable, hardwareFlip: false)
            #expect(physical == base.union(.hwCompletion))
            #expect(virtual == base)
        }
    }

    /// Feedback reports the rate the frame was timed by to version 3 clients
    /// only, and zero copy for a frame that scanned the client buffer out
    /// directly.
    @MainActor @Test func presentationFeedbackFlagsFollowTheBoundVersion() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        router.compositor = compositor
        WpPresentation().register(in: router)

        let client = try #require(WaylandTestClient(display: router.display))
        let globals = client.globals()
        let presentation = try #require(globals.first { $0.interface == "wp_presentation" })
        #expect(presentation.version == 3)
        let compositorID: UInt32 = 3
        let currentID: UInt32 = 4
        let olderID: UInt32 = 5
        let legacyID: UInt32 = 6
        let surfaceID: UInt32 = 7
        let currentFeedbackID: UInt32 = 8
        let olderFeedbackID: UInt32 = 9
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", compositorID, globals)
        for (id, version) in [(currentID, UInt32(3)), (olderID, UInt32(2)), (legacyID, UInt32(1))] {
            setup.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                $0.uint(presentation.name)
                $0.string("wp_presentation")
                $0.uint(version)
                $0.newId(id)
            }
        }
        setup.message(object: compositorID, opcode: 0) { $0.newId(surfaceID) }
        for (presentationID, feedbackID) in [
            (currentID, currentFeedbackID), (olderID, olderFeedbackID),
        ] {
            setup.message(object: presentationID, opcode: 1) {
                $0.object(surfaceID)
                $0.newId(feedbackID)
            }
        }
        setup.message(object: surfaceID, opcode: 6) { _ in }
        #expect(client.send(setup))
        client.pump()
        _ = client.drainEvents()

        let surface = try #require(surface(in: compositor, withWireObjectID: surfaceID))
        surface.renderClientSurfaceID = 300
        compositor.submitFrame(
            outputID: 1, outputGeneration: 1, submissionID: 9,
            contributions: [
                .direct(clientSurfaceID: 300, content: nil, width: 640, height: 480)
            ],
            shownRootSurfaceIDs: [])
        let timed: WpPresentationFeedbackKind = [.vsync, .hwClock, .hwCompletion, .fixedRate]
        compositor.presentSubmittedFrame(
            .init(outputID: 1, outputGeneration: 1, serial: 9),
            timestampNs: 3_000_000_000, refreshNs: 16_666_666, sequence: 5,
            flags: timed.rawValue)
        let events = client.drainEvents()

        let current = try #require(WireMessage.first(events, object: currentFeedbackID, opcode: 1))
        #expect(current.u32(24) == timed.union(.zeroCopy).rawValue)
        let older = try #require(WireMessage.first(events, object: olderFeedbackID, opcode: 1))
        #expect(
            older.u32(24)
                == WpPresentationFeedbackKind([.vsync, .hwClock, .hwCompletion, .zeroCopy]).rawValue
        )
        for index in UInt32(0)...2 {
            var update = WireBuilder()
            let first = 10 + 3 * index
            for (id, request) in [(currentID, first), (olderID, first + 1), (legacyID, first + 2)] {
                update.message(object: id, opcode: 1) {
                    $0.object(surfaceID)
                    $0.newId(request)
                }
            }
            update.message(object: surfaceID, opcode: 6) { _ in }
            #expect(client.send(update))
            client.pump()
            let serial = UInt64(first)
            surface.didImportContent(generation: serial)
            compositor.submitFrame(
                outputID: 1, outputGeneration: 1, submissionID: serial,
                contributions: [
                    .direct(clientSurfaceID: 300, content: serial, width: 640, height: 480)
                ],
                shownRootSurfaceIDs: [], clientDriven: index != 2)
            compositor.presentSubmittedFrame(
                .init(outputID: 1, outputGeneration: 1, serial: serial),
                timestampNs: 3_000_000_000 + serial * 10_000_000, refreshNs: 6_944_444,
                sequence: serial, flags: WpPresentationFeedbackKind.vsync.rawValue,
                variableRefresh: true)
            let reply = client.drainEvents()
            for id in first...(first + 2) {
                let message = try #require(WireMessage.first(reply, object: id, opcode: 1))
                #expect(message.u32(12) == (id == first + 2 ? 0 : 6_944_444))
                var expected: WpPresentationFeedbackKind = [.vsync, .zeroCopy]
                if id == first && index == 1 { expected.insert(.variableRate) }
                #expect(message.u32(24) == expected.rawValue)
            }
        }
    }
}
