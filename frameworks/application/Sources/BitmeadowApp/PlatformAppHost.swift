// The platform seam that resolves the run-loop-ownership fork.
//
// SwiftUI's `App.main()` blocks on the platform runloop. Here the frame loop lives in
// the platform *backend* — the compositor's io_uring loop when the app is the shell, the
// Android host, or a future standalone Linux app host — never in `BitmeadowApp`. So
// `BitmeadowApp` does not own or drive a loop: `App.main()` builds the scene graph into the
// backend's rendering context and hands control to the backend, which drives frames. The
// seam is a protocol the backend installs, mirroring the codebase's other inversion
// seams (the app-host bundle, `CompositorShellPolicy`, `CompositorRenderService`): the core owns
// the protocol; the platform side conforms and registers.

import BitmeadowDiagnostics
package import Layers
import BitmeadowUI

#if arch(wasm32)
/// Copied text assets of the currently installed browser application.
@MainActor
public enum WebResources {
    package static var lookup: ((String) -> String?)?

    /// Read a UTF-8 resource by file name, including its extension.
    /// Returns nil for an unknown name or after the document detaches.
    public static func text(named name: String) -> String? {
        lookup?(name)
    }
}
#endif

public struct SceneID: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        precondition(rawValue != 0, "SceneID.zero is reserved")
        self.rawValue = rawValue
    }
}

public enum SceneActivationPolicy: Sendable, Equatable {
    case automatic
    case nonactivating
}

/// Typed portable request made before a scene is built. A Wayland host maps the
/// role to its surface protocol while retaining anchors, exclusive zones,
/// keyboard interactivity, and configure/ack state entirely in its adapter.
public struct ScenePresentationRequest: Sendable, Equatable {
    public var id: SceneID
    public var title: String
    public var role: WindowRole
    public var activationPolicy: SceneActivationPolicy

    public init(
        id: SceneID,
        title: String,
        role: WindowRole,
        activationPolicy: SceneActivationPolicy
    ) {
        self.id = id
        self.title = title
        self.role = role
        self.activationPolicy = activationPolicy
    }
}

package enum PlatformAppHostError: Error, Sendable, Equatable {
    case alreadyLaunched
    case detached
    case contextUnavailable(String)
    case presentationFailed(String)
}

/// One application per host. Claim launch before calling user code and
/// keep the application alive through the last scene's teardown callbacks.
@MainActor
package final class ApplicationLifetime {
    fileprivate var started = false
    fileprivate var application: (any App)?
    fileprivate var groups: [SceneGroup] = []
    fileprivate var nextSceneID: UInt64 = 1
    package fileprivate(set) var isDetached = false

    package init() {}

    fileprivate func checkAttached() throws(PlatformAppHostError) {
        if isDetached { throw .detached }
    }
}

/// The backend an app runs on. A platform host owns each scene's rendering
/// context, its protocol surface, activation, teardown, and the frame loop.
@MainActor
package protocol PlatformAppHost: AnyObject {
    var lifetime: ApplicationLifetime { get }
    var interactionClock: UIClock { get }
    func tearDownScenes()

    /// Return the real visual context for one typed scene request.
    func makeContext(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> Context

    /// Construct the semantic services before any retained content for this
    /// scene. A production host installs its native adapters here.
    func makeServices(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> UIHostServices

    /// Adopt one retained scene. The host transitions it through activation
    /// states and eventually calls `disconnect()` before destroying its
    /// protocol surface and visual context.
    func present(
        _ scene: WindowScene,
        request: ScenePresentationRequest
    ) throws(PlatformAppHostError)

    /// Hand control to the host. Blocks on the host's runloop for a host that owns the
    /// process (a standalone app host), or returns immediately for a host whose loop is
    /// already running elsewhere (the compositor drives its io_uring loop; the app is
    /// mounted into it). Either way `BitmeadowApp` never spins a loop of its own.
    func run()
}

extension PlatformAppHost {
    package var interactionClock: UIClock { .continuous }

    package func detach() {
        guard !lifetime.isDetached else { return }
        lifetime.isDetached = true
        tearDownScenes()
        lifetime.groups.removeAll()
        lifetime.application = nil
    }
}

/// Process-wide registration for the installed `PlatformAppHost` and the `App.main()`
/// launch sequence. A backend whose loop runs elsewhere installs its host at bring-up;
/// a platform whose host owns the process supplies it as the launch default.
@MainActor
package enum BitmeadowAppRuntime {
    private static var installedHost: (any PlatformAppHost)?

    // The consumer entry has C linkage and cannot return a Swift error. Keep
    // its result in the synchronous calling scope, independent of installHost.
    private final class Invocation {
        var host: (any PlatformAppHost)?
        var failure: (any Error)?

        init(_ host: any PlatformAppHost) { self.host = host }
    }

    private static var invocation: Invocation?

    package static func enter(on host: any PlatformAppHost, _ entry: @MainActor () -> Void) throws {
        guard invocation == nil, !host.lifetime.started else {
            throw PlatformAppHostError.alreadyLaunched
        }
        try host.lifetime.checkAttached()
        let call = Invocation(host)
        invocation = call
        defer { invocation = nil }
        entry()
        if let failure = call.failure {
            host.detach()
            throw failure
        }
        guard call.host == nil else {
            host.detach()
            throw PlatformAppHostError.presentationFailed(
                "Application entry did not call App.main()")
        }
    }

    /// Install the platform backend's host. Call once, before the app's `main()` runs
    /// (at the backend's bring-up). An installed host takes precedence over the
    /// platform's default host. The embedding owner retains it after launch.
    package static func installHost(_ host: any PlatformAppHost) {
        installedHost = host
    }

    /// The `App.main()` launch sequence: the installed host if there is one,
    /// otherwise the platform default the entry point supplies. With neither the
    /// launch refuses to build an unpresented scene; tests and tools opt into
    /// `InMemoryAppHost` explicitly.
    package static func launch<A: App>(
        _ appType: A.Type,
        defaultHost: () -> (any PlatformAppHost)? = { nil }
    ) {
        if let call = invocation {
            guard let host = call.host else {
                call.failure = PlatformAppHostError.alreadyLaunched
                return
            }
            call.host = nil
            do {
                try start(appType, on: host)
            } catch {
                call.failure = error
            }
            return
        }
        guard let host = installedHost ?? defaultHost() else {
            writeStderr(
                "BitmeadowApp: no PlatformAppHost available; refusing to build "
                    + "an unpresented application scene.\n")
            return
        }
        installedHost = nil
        do {
            try start(appType, on: host)
        } catch {
            writeStderr("BitmeadowApp: failed to build the app scene: \(error)\n")
        }
    }

    /// An embedding owner can launch independently of process registration.
    package static func start<A: App>(_ appType: A.Type, on host: any PlatformAppHost) throws {
        try register(appType, on: host)
        do {
            for index in host.lifetime.groups.indices {
                try attach(index, on: host)
            }
        } catch {
            host.detach()
            throw error
        }
        host.run()
    }

    /// UIKit owns the launch loop and can connect the first session later.
    package static func register<A: App>(_ appType: A.Type, on host: any PlatformAppHost) throws {
        let lifetime = host.lifetime
        try lifetime.checkAttached()
        guard !lifetime.started else { throw PlatformAppHostError.alreadyLaunched }
        lifetime.started = true
        let app = A()
        try lifetime.checkAttached()
        lifetime.application = app
        var groups: [SceneGroup] = []
        app.body.collectDeclarations(into: &groups)
        try lifetime.checkAttached()
        lifetime.groups = groups
    }

    /// A failed connection consumes its identity but owns no other sessions.
    package static func attach(_ index: Int, on host: any PlatformAppHost) throws {
        let lifetime = host.lifetime
        try lifetime.checkAttached()
        guard lifetime.groups.indices.contains(index) else {
            throw PlatformAppHostError.presentationFailed("unknown scene group")
        }
        let id = SceneID(rawValue: lifetime.nextSceneID)
        lifetime.nextSceneID += 1
        try lifetime.groups[index].attach(id, on: host)
    }
}

/// Explicit in-memory host for tests and scene-description tools.
@MainActor
package final class InMemoryAppHost: PlatformAppHost {
    package let lifetime = ApplicationLifetime()
    package let interactionClock: UIClock
    private let runtimeHost = LayerRuntimeHost.inMemory()
    package private(set) var presentedScenes:
        [(request: ScenePresentationRequest, scene: WindowScene)] = []

    package init(clock: UIClock = .continuous) {
        interactionClock = clock
    }

    package func makeContext(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> Context {
        do {
            return try Context(
                id: ContextID(rawValue: UInt32(truncatingIfNeeded: request.id.rawValue)),
                commitSink: InMemoryCommitSink(runtimeHost: runtimeHost))
        } catch {
            throw .contextUnavailable(String(describing: error))
        }
    }

    package func makeServices(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> UIHostServices {
        _ = request
        return .inMemory()
    }

    package func present(
        _ scene: WindowScene,
        request: ScenePresentationRequest
    ) throws(PlatformAppHostError) {
        presentedScenes.append((request, scene))
    }

    package func run() {}

    package func tearDownScenes() {
        let scenes = presentedScenes
        presentedScenes.removeAll()
        for entry in scenes.reversed() {
            do {
                try entry.scene.disconnect()
            } catch {
                writeStderr("Scene disconnect failed: \(error)")
            }
            // Each in-memory scene owns its services, even if a client retains the context.
            entry.scene.uiContext.services.pasteboard.shutdown()
            entry.scene.uiContext.imageRequests.shutdown()
        }
    }
}

@MainActor
struct SceneGroup {
    let title: String
    let role: WindowRole
    let activationPolicy: SceneActivationPolicy
    let makeContent: @MainActor () throws -> View

    func attach(_ id: SceneID, on host: any PlatformAppHost) throws {
        let request = ScenePresentationRequest(
            id: id,
            title: title,
            role: role,
            activationPolicy: activationPolicy)

        try host.lifetime.checkAttached()
        let services = try host.makeServices(for: request)
        guard services.validateForRetainedMaterialization() else {
            throw PlatformAppHostError.contextUnavailable(
                "a production text backend is required before retained UI materialization")
        }
        try host.lifetime.checkAttached()
        let visualContext = try host.makeContext(for: request)
        try host.lifetime.checkAttached()
        let uiContext = UIContext(
            services: services,
            resourceHostHandle: visualContext.commitSink.resourceHostHandle,
            runtimeHost: visualContext.runtimeHost,
            clock: host.interactionClock)
        let scene = try Application.withContexts(
            uiContext: uiContext,
            visualContext: visualContext
        ) {
            let root = try makeContent()
            try host.lifetime.checkAttached()
            let window = Window(
                title: title,
                role: role,
                level: .normal,
                styleMask: [.titled, .closable, .resizable])
            window.setContentView(root)
            return WindowScene(
                windows: [window],
                uiContext: uiContext,
                visualContext: visualContext)
        }
        do {
            try host.lifetime.checkAttached()
            try host.present(scene, request: request)
            try host.lifetime.checkAttached()
        } catch {
            do {
                try scene.disconnect()
            } catch {
                writeStderr("Unpresented scene disconnect failed: \(error)")
            }
            throw error
        }
    }
}

@MainActor
func writeStderr(_ message: String) {
    BitmeadowLogger(subsystem: "app-host").error(
        message.last == "\n" ? String(message.dropLast()) : message)
}
